# Brave Guard for macOS

**[Download BraveGuard.dmg](https://github.com/TanTVN-221/faceid-macos-app/releases/download/v0.7.1/BraveGuard.dmg) · [v0.7.1 pre-release](https://github.com/TanTVN-221/faceid-macos-app/releases/tag/v0.7.1) · By Nhật Tân**

Brave Guard hides Brave’s windows and asks you to unlock them before you return to browsing. Look at the camera or use Touch ID while the camera is scanning. If the scan fails, you can use a four-digit profile PIN or your Mac password.

> **Privacy limits.** Try Brave Guard with a non-sensitive page first. An earlier on-screen test recorded two frames with readable text while a locked Brave window was being hidden again. A tab title or page content can appear briefly. The Mac webcam uses 2D images and lacks the depth and infrared checks of [Apple Face ID](https://support.apple.com/en-us/102381). A photo, video or another person could fool it. Brave Guard controls window visibility. Anyone with access to your Mac account can still access the browser data on disk.

## What’s new in v0.7.1

- **More angles.** Choose a guided nine-angle scan or a shorter five-angle scan. If you already have a profile, use **Faces → Update angles** to add the new views and keep your PIN.
- **More time after wake.** Camera startup no longer uses up the ten-second scan. An interrupted scan restarts once the Mac wakes and the screen unlocks.
- **Faster fallback.** The PIN field opens automatically after a failed scan. You can still use Touch ID while typing or choose **Mac password…**.

## 1. Install Brave Guard

You’ll need **macOS 13 or later** and **Brave Stable**, the regular release of the browser. The packaged installer is for **Apple silicon** Macs. To check yours, open **Apple menu → About This Mac** and look for an Apple M-series chip.

Download the disk image above or [build from source](#build-from-source). The pre-release uses an ad-hoc signature. macOS may ask for confirmation before opening it. You can check the installer’s SHA-256 against the value on the release page.

1. Open `BraveGuard.dmg` and drag **Brave Guard** into **Applications**. If you’re updating, choose **Quit Brave Guard…** from the shield menu first, then choose **Replace** when Finder asks.
2. Open **Brave Guard** from Applications. Use Touch ID or your Mac login password to open its settings. macOS asks again each time you reopen the settings window.
3. If the app opens in Vietnamese, choose **Cài đặt → Ngôn ngữ → English**. You can now follow the English labels below.

Closing the settings window leaves Brave Guard running. To get back to it, click the **shield** in the menu bar at the top of your screen and choose **Open Brave Guard**.

## 2. Register a face and set its required PIN

Open **Faces**. The bottom of the sidebar shows the author and installed version. Select **Add face** and enter a profile name. If you already have a profile, choose **Update angles** beside its name. Updating keeps your PIN and original front-facing reference.

![Faces in light mode showing Update angles, Compare and version 0.7.1.](docs/images/faces.png)

Choose a scan mode and click **Start scan**. Allow camera access if macOS asks.

- **Circle · 9 angles** starts with a front view. Slowly move your head in a small circle. Guide the dot toward the highlighted marks. Each completed section turns green. The four diagonal views count, too. You can fill the sections in any order.
- **Quick · 5 angles** starts with a front view, then captures both sides, chin down and chin up. This mode works with smaller movements.

<p align="center">
  <img src="docs/images/circle-choice.png" width="320" alt="Choose Circle or Quick before starting." />
  <img src="docs/images/circle-sweep.png" width="320" alt="Six of nine angles complete. The highlighted marks point down and left." />
</p>

These examples use a placeholder icon. During your scan, the circle shows your live camera preview.

1. Look straight at the camera until the first angle is captured. Keep both eyes visible and follow the prompts. You can save a new profile early after the first angle. Updates require all the angles in the selected mode and finish automatically.
2. For a new profile, when the **Set PIN** sheet opens, type four digits. The first box already has keyboard focus. After the fourth digit, focus moves to **Confirm PIN** automatically. You can also paste a four-digit PIN, including one that starts with zero.
3. Enter the same four digits again. Press **Return** or click **Save PIN** to save the face and PIN together. **Cancel** discards the new enrollment. To change a saved PIN later, choose **Faces → PIN** beside the profile name.

![Set PIN for Minh in dark mode. Four dots fill the first row. The blue outline on the first Confirm PIN box shows where the next digit goes.](docs/images/set-pin.png)

If more than one person may have appeared during enrollment on an older version, delete that profile and enroll again. Updating the app does not review previously saved samples.

During enrollment, the bundled SFace model compares each new angle with the original front view. If tracking stops, face forward again to resume with your existing progress. Camera images are processed in memory. Brave Guard stores the face profile in the Keychain on your Mac.

Unlock and **Compare** use SFace for profiles with a front-facing SFace sample. New scans also save one SFace sample per additional direction. Two supporting directions can help verify a turned face that still resembles the front view. Profiles from before SFace continue to use the older texture comparison until you choose **Update angles**.

## 3. Turn on protection and try your first unlock

1. In **Settings**, turn on **Protect Brave windows**. Read the preview notice and choose **Enable for testing**.
2. Turn on **Scan my face when Brave opens** and approve the change with Touch ID or your Mac password. Leave this switch off if you prefer the standard macOS authentication prompt.
3. Click **Lock Brave now**. Settings closes. From the shield menu in the menu bar, choose **Open Brave…**. In the **Unlock Brave** window, look at the camera. If **Use Touch ID** appears, you can rest an enrolled finger on your keyboard’s Touch ID sensor **while the camera is scanning**. The first successful method opens Brave.

Brave stays unlocked when you switch between apps in the same session. Use **shield menu → Lock Brave now** to lock it again. Quitting Brave, locking your Mac’s screen, or putting the Mac to sleep also locks Brave.

### If the face scan fails

Brave Guard starts its **10-second** scan with the first analyzed frame. An initial mismatch gives you time to adjust your position. If the camera fails or sends no frames for 15 seconds during startup, the app goes directly to the fallback screen. Sleep or a locked screen cancels authentication. An interrupted Brave Guard prompt starts a fresh check when the Mac is ready again.

If your profile has a current PIN, the four boxes appear automatically. Select your profile if needed, type your PIN and press **Return** or click **Unlock**. You can also touch the Touch ID sensor while entering the PIN. Either method can unlock Brave on its own.

![The PIN form opens automatically with Touch ID and a separate Mac password button.](docs/images/unlock-options.png)

Choose **Mac password…** to use the macOS authentication dialog. If it offers Touch ID first, choose **Use Mac password** there. Enter your Mac password only in the system dialog. **Cancel** leaves Brave locked.

![The PIN window with three filled boxes. Touch ID remains available.](docs/images/enter-pin.png)

## Everyday settings

| To do this | Choose |
| --- | --- |
| Start Brave Guard when you log in | **Settings → Open at login** |
| Switch between English and Vietnamese | **Settings → Language** |
| Follow your Mac’s appearance or choose light or dark | **Settings → Appearance → System, Light, or Dark** |
| Test a saved face profile | **Faces → Compare** beside the profile name |

## Troubleshooting

- **The camera doesn’t start.** Check that **Scan my face when Brave opens** is on. If you previously denied camera access, open Brave Guard’s **Settings**, click **Open camera privacy settings…**, and allow Brave Guard to use the camera.
- **My face stops matching when I move.** Center one face in the frame so both eyes are visible. Move a little closer if prompted. Choose **Faces → Update angles → Circle · 9 angles** and scan at your usual working distance.
- **I don’t see the PIN field, or I’ve forgotten my PIN.** The PIN option appears after an unsuccessful scan if a profile has a four-digit PIN. For a profile with a missing or older six-digit PIN, open Brave Guard with Touch ID or your Mac password and choose **Faces → Set PIN**. The existing face becomes available immediately after you save the new PIN. To change a current PIN, choose **Faces → PIN**.
- **Brave Guard can’t read my profile after an update.** Choose **Settings → Check profile access…** and follow the Keychain prompt if macOS asks for permission. Settings lists any profiles it still cannot read. Your other readable profiles and their PINs remain available.

## Build from source

The repository includes the Swift source and the face recognition model. The disk image is generated locally in the ignored `build/` folder. The default build uses an ad-hoc signature and produces an app for the architecture of the Mac running the build.

To build it, install Apple’s command line tools with `xcode-select --install` if needed. Open Terminal in the folder containing the `Makefile` and run the following command.

```sh
make dmg
```

Open the resulting `build/BraveGuard.dmg` and follow the installation steps above. To run the automated tests, use `make test`. To try the nine-angle scan and a fresh camera comparison without saving a profile, run `make test-webcam` and follow the prompts in the test window.

The bundled face recognition model is a Core ML conversion of [OpenCV Zoo SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface). Its [Apache 2.0 license](Resources/SFace/LICENSE) ships with the app. The build uses the included model and requires no Python packages or model download.
