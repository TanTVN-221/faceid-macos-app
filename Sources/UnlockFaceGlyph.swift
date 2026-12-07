import AVFoundation
import SwiftUI

/// Only the graphics animate. The native camera layer keeps its identity across observations.
struct UnlockFaceGlyph: View {
    let preview: AVCaptureVideoPreviewLayer?
    let progress: Double
    let outcome: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.colorScheme) private var scheme
    private var tint: Color {
        if outcome == false { return .orange }
        return scheme == .dark ? .mint : Color(red: 0.03, green: 0.43, blue: 0.39)
    }

    var body: some View {
        ZStack {
            Circle().fill(tint.opacity(scheme == .dark ? 0.10 : 0.07))
            if let preview {
                LiveCameraView(preview: preview).id(ObjectIdentifier(preview))
                    .frame(width: 190, height: 190).clipShape(Circle())
                    .accessibilityHidden(true)
            }
            Circle().strokeBorder(tint.opacity(0.22), lineWidth: 1)
            Circle().trim(from: 0, to: outcome == nil ? progress : 1)
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 0.09), value: progress)
            if outcome == true {
                ConfirmationCheck(reduceMotion: reduceMotion, tint: tint)
            } else {
                if preview == nil {
                    Image(systemName: outcome == false ? "arrow.counterclockwise" : "faceid")
                        .font(.system(size: 56, weight: .light))
                        .foregroundStyle(tint)
                }
                if preview != nil {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 112, weight: .ultraLight))
                        .foregroundStyle(progress > 0 ? Color.mint : .white)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .scaleEffect(progress > 0 ? 0.91 : 1)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: progress > 0)
                }
            }
        }
        .frame(width: 216, height: 216)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(outcome.map { $0 ? uiText("Đã nhận diện khuôn mặt", "Face recognized") : uiText("Quét chưa thành công", "Scan unsuccessful") }
            ?? uiText("Tiến độ quét \(Int(progress * 100)) phần trăm", "Scan \(Int(progress * 100)) percent complete"))
    }
}

private struct ConfirmationCheck: View {
    let reduceMotion: Bool
    let tint: Color
    @State private var visible = false

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 5, y: 33))
            path.addLine(to: CGPoint(x: 27, y: 55))
            path.addLine(to: CGPoint(x: 76, y: 5))
        }
        .trim(from: 0, to: visible || reduceMotion ? 1 : 0)
        .stroke(tint, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        .frame(width: 81, height: 60)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { visible = true }
        }
    }
}
