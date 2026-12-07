"""Convert the pinned OpenCV SFace ONNX to the bundled Core ML model.

Usage: python convert_sface.py source.onnx SFace.mlmodel
Requires coremltools 8.3, onnx 1.17 and numpy 1.26 (build-time only).
"""
import hashlib
import sys
from pathlib import Path

import coremltools as ct
import onnx
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder
from onnx import helper, numpy_helper

source, destination = map(Path, sys.argv[1:])
if hashlib.sha256(source.read_bytes()).hexdigest() != "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79":
    raise ValueError("Expected the original OpenCV Zoo SFace 2021dec model")

graph = onnx.load(source).graph
weights = {t.name: numpy_helper.to_array(t) for t in graph.initializer}
builder = NeuralNetworkBuilder([("data", datatypes.Array(3, 112, 112))],
                               [("fc1", datatypes.Array(128))])
aliases = {}
for node in graph.node:
    name = node.output[0]
    source_name = aliases.get(node.input[0], node.input[0])
    args = dict(name=name, input_name=source_name, output_name=name)
    params = [weights[k] for k in node.input[1:]]
    attrs = {a.name: helper.get_attribute_value(a) for a in node.attribute}
    if node.op_type in ("Sub", "Mul", "Dropout"):
        # Sub and Mul become image preprocessing; Dropout is identity at inference.
        aliases[name] = source_name
    elif node.op_type == "Conv":
        w, = params
        channels, per_group, height, width = w.shape
        top, left, bottom, right = attrs["pads"]
        sy, sx = attrs["strides"]
        builder.add_convolution(**args, kernel_channels=per_group, output_channels=channels,
                                height=height, width=width, stride_height=sy, stride_width=sx,
                                border_mode="valid", groups=attrs["group"], W=w.transpose(2, 3, 1, 0),
                                b=None, has_bias=False, padding_top=top, padding_left=left,
                                padding_bottom=bottom, padding_right=right)
    elif node.op_type == "BatchNormalization":
        gamma, beta, mean, variance = params
        builder.add_batchnorm(**args, channels=gamma.size, gamma=gamma, beta=beta,
                              mean=mean, variance=variance, epsilon=attrs["epsilon"])
    elif node.op_type == "PRelu":
        builder.add_activation(**args, non_linearity="PRELU", params=params[0].ravel())
    elif node.op_type == "Flatten":
        builder.add_flatten(**args, mode=0)
    elif node.op_type == "Gemm":
        w, b = params
        builder.add_inner_product(**args, W=w, b=b, input_channels=w.shape[1],
                                  output_channels=w.shape[0], has_bias=True)
    else:
        raise ValueError(node.op_type)

scale = float(weights["scalar_op2"].item())
bias = -float(weights["scalar_op1"].item()) * scale
builder.set_pre_processing_parameters(image_input_names=["data"], image_scale=scale,
                                      red_bias=bias, green_bias=bias, blue_bias=bias)
builder.spec.description.metadata.shortDescription = "OpenCV Zoo SFace 2021dec, converted to Core ML with FP16 weights"
builder.spec.description.metadata.license = "Apache-2.0"
spec = ct.models.utils._convert_neural_network_spec_weights_to_fp16(builder.spec)
ct.models.utils.save_spec(spec, str(destination))
