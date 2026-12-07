# Brave Guard for macOS

**Version 0.6.12 · Author: Nhật Tân**

Brave Guard hides Brave’s windows and asks you to unlock them before you return to browsing. Look at the camera or use Touch ID while the camera is scanning. If the scan fails, you can use a four-digit profile PIN or your Mac password.

> **Privacy limits in version 0.6.12.** Try Brave Guard with a non-sensitive page first. An earlier on-screen test recorded two frames with readable text while a locked Brave window was being hidden again. A tab title or page content can appear briefly. The 2D camera can mistake a photo or another person for you. Brave Guard controls window visibility. Anyone with access to your Mac account can still access the browser data on disk.

## 1. Install Brave Guard

You’ll need **macOS 13 or later** and **Brave Stable**, the regular release of the browser. The packaged installer is for **Apple silicon** Macs. To check yours, open **Apple menu → About This Mac** and look for an Apple M-series chip.

[Download BraveGuard.dmg for Apple silicon (v0.6.12 pre-release)](https://github.com/TanTVN-221/faceid-macos-app/releases/download/v0.6.12/BraveGuard.dmg). The [release page](https://github.com/TanTVN-221/faceid-macos-app/releases/tag/v0.6.12) lists the installer under **Assets**. If you prefer to build the app yourself, follow [Build from source](#build-from-source).

1. Open `BraveGuard.dmg` and drag **Brave Guard** into **Applications**. If you’re updating, choose **Quit Brave Guard…** from the shield menu first, then choose **Replace** when Finder asks.
2. Open **Brave Guard** from Applications. Use Touch ID or your Mac login password to open its settings. macOS asks again each time you reopen the settings window.
3. If the app opens in Vietnamese, choose **Cài đặt → Ngôn ngữ → English**. You can now follow the English labels below.

Closing the settings window leaves Brave Guard running. To get back to it, click the **shield** in the menu bar at the top of your screen and choose **Open Brave Guard**.

## 2. Register a face and set its required PIN

Open **Faces**. The bottom of the sidebar shows the author and installed version. Select **Add face**, enter a profile name, and click **Start scan**. Allow camera access if macOS asks.

![Faces in light mode with a sample profile named Minh and the sidebar showing Author: Nhật Tân and Version 0.6.12.](docs/images/faces.png)

1. Look straight at the camera until the first angle is captured. To finish early, choose the button that saves the captured angle. For all five angles, turn slightly left and right, then dip and lift your chin. You can do the last four in any order. Hold each position until the counter advances.
2. When the **Set PIN** sheet opens, type four digits. The first box already has keyboard focus. After the fourth digit, focus moves to **Confirm PIN** automatically. You can also paste a four-digit PIN, including one that starts with zero.
3. Enter the same four digits again. Press **Return** or click **Save PIN** to save the face and PIN together. **Cancel** discards the new enrollment. To change a saved PIN later, choose **Faces → PIN** beside the profile name.

![Set PIN for Minh in dark mode. Four dots fill the first row. The blue outline on the first Confirm PIN box shows where the next digit goes.](docs/images/set-pin.png)

If more than one person may have appeared during enrollment on an older version, delete that profile and enroll again. Updating the app does not review previously saved samples.

During enrollment, the bundled SFace model compares every angle with your original front-facing sample on this Mac. If the camera loses track, face forward again to resume with the angles already captured. Camera images are processed in memory. Brave Guard stores the face profile in the Keychain on your Mac.

## 3. Turn on protection and try your first unlock

1. In **Settings**, turn on **Protect Brave windows**. Read the preview notice and choose **Enable for testing**.
2. Turn on **Scan my face when Brave opens** and approve the change with Touch ID or your Mac password. Leave this switch off if you prefer the standard macOS authentication prompt.
3. Click **Lock Brave now**. Settings closes. From the shield menu in the menu bar, choose **Open Brave…**. In the **Unlock Brave** window, look at the camera. If **Use Touch ID** appears, you can rest an enrolled finger on your keyboard’s Touch ID sensor **while the camera is scanning**. The first successful method opens Brave.

Brave stays unlocked when you switch between apps in the same session. Use **shield menu → Lock Brave now** to lock it again. Quitting Brave, locking your Mac’s screen, or putting the Mac to sleep also locks Brave.

### If the face scan fails

Once the camera preview or first frame arrives, the app allows up to **10 seconds** to verify a face. A failed match can end the scan sooner. Choose **Use PIN**, or **Touch ID or Mac password** to let macOS verify you. Choose **Cancel** to leave Brave locked.

![The Brave is locked window after a face mismatch, offering Use PIN and Touch ID or Mac password.](docs/images/unlock-options.png)

If you choose **Use PIN**, select your profile if prompted, type all four digits in the focused field, then press **Return** or click **Unlock**. Each filled box shows a dot so your PIN stays hidden.

![The PIN window for Minh with three filled boxes and the fourth box ready for the last digit.](docs/images/enter-pin.png)

## Everyday settings

| To do this | Choose |
| --- | --- |
| Start Brave Guard when you log in | **Settings → Open at login** |
| Switch between English and Vietnamese | **Settings → Language** |
| Follow your Mac’s appearance or choose light or dark | **Settings → Appearance → System, Light, or Dark** |
| Test a saved face profile | **Faces → Compare** beside the profile name |

## Troubleshooting

- **The camera doesn’t start.** Check that **Scan my face when Brave opens** is on. If you previously denied camera access, open Brave Guard’s **Settings**, click **Open camera privacy settings…**, and allow Brave Guard to use the camera.
- **My face stops matching when I move.** Center one face in the frame so both eyes are visible. Move a little closer if prompted. To capture your usual head positions, choose **Faces → Update angles** and complete all five angles.
- **I don’t see Use PIN, or I’ve forgotten my PIN.** The PIN option appears after an unsuccessful scan if a profile has a four-digit PIN. For a profile with a missing or older six-digit PIN, open Brave Guard with Touch ID or your Mac password and choose **Faces → Set PIN**. The existing face becomes available immediately after you save the new PIN. To change a current PIN, choose **Faces → PIN**.
- **Brave Guard can’t read my profile after an update.** Choose **Settings → Check profile access…** and follow the Keychain prompt if macOS asks for permission. Settings lists any profiles it still cannot read. Your other readable profiles and their PINs remain available.

## Build from source

The repository includes the Swift source and the enrollment model. The disk image is generated locally in the ignored `build/` folder. The default build uses an ad-hoc signature and produces an app for the architecture of the Mac running the build.

To build it, install Apple’s command line tools with `xcode-select --install` if needed. Open Terminal in the folder containing the `Makefile` and run the following command.

```sh
make dmg
```

Open the resulting `build/BraveGuard.dmg` and follow the installation steps above. To run the automated tests, use `make test`. To test all five poses using the Mac webcam without saving a profile, run `make test-webcam` and follow the prompts in the test window.

The bundled enrollment model is a Core ML conversion of [OpenCV Zoo SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface). Its [Apache 2.0 license](Resources/SFace/LICENSE) ships with the app. The build uses the included model and requires no Python packages or model download.
