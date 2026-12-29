# Brave Guard for macOS

**[Download Brave Guard v0.9.3 for Apple silicon](https://github.com/TanTVN-221/faceid-macos-app/releases/download/v0.9.3/BraveGuard.dmg) · [Pre-release notes](https://github.com/TanTVN-221/faceid-macos-app/releases/tag/v0.9.3) · [Build from source](#build-from-source) · By Nhật Tân**

Brave Guard hides the windows of Mac apps you choose. Unlock an app with Touch ID or your Mac password. If you enable the camera, you can also use your face or enter a four-digit profile PIN after a failed scan.

![Brave Guard 0.9.3 showing three protected apps, two unlocked apps and the countdown before Brave locks.](docs/images/applications.png)

> **Try each app with non-sensitive content first.** macOS may display a window before Brave Guard can hide it. An earlier test recorded two readable frames in Brave. Some apps may refuse to hide. Brave Guard can’t prevent a process from running, hide notifications, encrypt files or protect your apps when Guard is closed. Its 2D webcam check lacks the depth and infrared checks of [Apple Face ID](https://support.apple.com/en-us/102381). A photo, video or another person could fool it.

## What’s new in v0.9.3

This release includes the updated **Applications** page and all the **Faces** improvements from v0.9.2.

- Use **Protected** or **Unlocked** to narrow the list. Search within either filter by app name or bundle identifier.
- See how long an unlocked app will stay open after you switch away. The countdown turns orange in the last ten seconds.
- Warnings about windows that couldn’t be hidden remain visible even if an earlier message is still on screen.

### Profile management in v0.9.2

- Check each profile’s app permissions directly under its name. Brave Guard also flags profiles that need a four-digit PIN or couldn’t be read from Keychain.
- Search longer app lists and clear a profile’s permissions in one step. Review your changes before you save. If you undo all edits, **Save** stays disabled and your apps stay open.
- Restarting a scan discards frames and timeout messages from the previous attempt.

### Unlock improvements in v0.9.1

- If Touch ID is interrupted, choose **Retry Touch ID** while the camera keeps scanning or while you type your PIN. Digits you’ve entered stay in place.
- After a wrong PIN, a countdown shows when you can try again. The PIN field regains focus automatically. You can still use Touch ID, your Mac password or another eligible profile while you wait.
- Changing a PIN or deleting a profile cancels an unlock already in progress. Reopen the app to authenticate with the updated profiles.

### Profile permissions in v0.9.0

Each face profile can have its own list of allowed apps. For example, a guest can unlock Brave with their face or PIN while Mail stays restricted to you. Lock already open apps before handing over your Mac.

## 1. Install Brave Guard

On an **Apple silicon Mac running macOS 13 or later**, [download BraveGuard.dmg for v0.9.3](https://github.com/TanTVN-221/faceid-macos-app/releases/download/v0.9.3/BraveGuard.dmg). This pre-release is ad-hoc signed. macOS may prevent it from opening.

If you’re upgrading from v0.8.1, review existing profiles in **Faces → Access**. Older versions can’t read restricted profiles.

1. Open `BraveGuard.dmg` and drag **Brave Guard** into **Applications**. If you’re updating, choose **Quit Brave Guard…** from the shield menu first, then choose **Replace** when Finder asks.
2. Open **Brave Guard** from Applications. Use Touch ID or your Mac login password to open its settings. macOS asks again each time you reopen the settings window.
3. If the app opens in Vietnamese, choose **Cài đặt → Ngôn ngữ → English**. You can now follow the English labels below.

Closing the settings window leaves Brave Guard running. To get back to it, click the **shield** in the menu bar at the top of your screen and choose **Open Brave Guard**.

## 2. Choose apps to protect

1. Open **Applications** in the sidebar. Search for an app by name and turn on its switch. Confirm with Touch ID or your Mac password. An open app may disappear as soon as you confirm.
2. If you can’t find an app, click **Add…**, select its `.app` file and click **Protect**. Hold Command to select several apps. App names may follow your Mac’s language.
3. Click **Open…** next to a protected app. Confirm the app name in the prompt and authenticate. Use **Lock now** to hide it again. To stop protecting it, turn off its switch and confirm.

Brave Guard supports ordinary Mac apps with windows. It skips background helpers, menu-bar-only apps, Brave Guard itself and certain system apps such as Finder and System Settings. If you see **Could not hide windows**, the content may still be visible. Close that app manually.

### Check which apps are unlocked

In v0.9.3, choose **Unlocked** to see protected apps you can still use without authenticating again. Click **Lock now** beside one app to end its session. **Lock all** locks every protected app, including those outside your current search. The filter counts always show totals across all apps.

### Set an auto-lock timer

Click the **timer** beside a protected app. Select a setting and confirm with Touch ID or your Mac password. Saving a change locks that app immediately. Other apps keep their own settings.

| Setting | What happens when you switch to another app |
| --- | --- |
| **Off** (default) | The app stays unlocked until you lock it, quit it, lock the screen or put the Mac to sleep. |
| **Immediately** | Brave Guard hides the app and requires authentication when you return. |
| **30 seconds**, **1 minute**, **5 minutes** or **15 minutes** | The app stays accessible during the delay. Returning early cancels the timer. Switching away again starts a fresh delay. |

The timer starts when another app takes the foreground. It does not count idle time while you’re still in the same app. Opening Brave Guard settings counts as a switch. Moving between other apps won’t extend a running timer. Turning off protection for an app removes its timer.

In v0.9.3, **Locks in 0:42** under an app name means 42 seconds remain. The timer menu still shows the full delay you chose. When time runs out, the app leaves the **Unlocked** list.

## 3. Optional face unlock and required profile PIN

Skip this section if you prefer Touch ID or your Mac password. **New profiles start with no app permissions.** Existing profiles retain their permissions, including unrestricted access for profiles from v0.8.1. Review them before sharing your Mac.

Open **Faces**. The bottom of the sidebar shows the author and installed version. Select **Add face** and enter a profile name. If you already have a profile, choose **Update angles** beside its name. Updating keeps your PIN and original front-facing reference.

![Faces in v0.9.2 shows An with access to all apps, Linh with no access and Minh with access to one app.](docs/images/faces.png)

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
3. Enter the same four digits again. Press **Return** or click **Save PIN** to save the face and PIN together. **Cancel** discards the new enrollment. After saving, choose which apps the profile may unlock in **Access**. If you cancel this step, the profile stays saved with no app permissions. To change a saved PIN later, choose **Faces → PIN** beside the profile name.

![Set PIN for Minh in dark mode. Four dots fill the first row. The blue outline on the first Confirm PIN box shows where the next digit goes.](docs/images/set-pin.png)

If more than one person may have appeared during enrollment on an older version, delete that profile and enroll again. Updating the app does not review previously saved samples.

During enrollment, the bundled SFace model compares each new angle with the original front view. If tracking stops, face forward again to resume with your existing progress. Camera images are processed in memory. Brave Guard stores the face profile in the Keychain on your Mac.

Unlock and **Compare** use SFace for profiles with a front-facing SFace sample. New scans also save one SFace sample per additional direction. Two supporting directions can help verify a turned face that still resembles the front view. Profiles from before SFace continue to use the older texture comparison until you choose **Update angles**.

### Choose apps for a profile

1. Go to **Faces → Access** beside the profile name. If needed, set its four-digit PIN first.
2. Leave **All current and future protected apps** off and check only the apps this person can open. With more than five apps, you can search by app name or bundle identifier. Searching leaves other selections intact.
3. To pause access without deleting the profile, choose **Clear all**. This clears every selection, including apps hidden by the search.
4. Choose **Save** and approve with Touch ID or your Mac password. **Cancel** discards your edits.

<img src="docs/images/permissions.png" width="430" alt="Minh’s Access panel shows a search field, Brave Browser selected and a Clear all button." />

**All apps** includes apps you protect in the future. A number counts only currently protected apps. **Protection off** marks saved permissions that will apply again if you restore protection. To remove one, uncheck the app and save.

Saving permissions, changing a PIN or deleting a profile locks all protected apps. Requests waiting during a permission change keep their order and use the saved permissions.

The same list applies to face matching and PIN entry. New apps stay excluded from restricted profiles until you select them. Changing a PIN or updating face angles preserves the list in Keychain. Permissions follow the app identifier, even if you turn protection off and back on.

Touch ID and the Mac password can still open any protected app. If no eligible profile is allowed, Brave Guard uses macOS authentication directly. Restrictions apply at unlock time. Anyone using an already unlocked app can see its windows.

## 4. Try face unlock

1. In **Settings**, turn on **Scan my face when a protected app opens**. Confirm with Touch ID or your Mac password. This setting applies to all protected apps and locks them again.
2. Click the menu bar **shield**, choose a protected app, then choose **Open…** under its name. When starting a closed app from this menu, Brave Guard asks for approval before launching it.
3. Look at the camera. If **Use Touch ID** appears, you can rest an enrolled finger on the Touch ID sensor **while the camera is scanning**. The first successful method unlocks that app.

Quitting a protected app ends its unlock session. Screen lock and sleep lock all apps immediately, even during a delay. To lock it without quitting, choose its name in the shield menu and click **Lock now**. **Lock all** also cancels any waiting requests.

### If the face scan fails

Brave Guard starts its **10-second** scan with the first analyzed frame. An initial mismatch gives you time to adjust your position. If the camera fails or sends no frames for 15 seconds during startup, the app goes directly to the fallback screen. Sleep or a locked screen cancels authentication. An interrupted Brave Guard prompt starts a fresh check when the Mac is ready again.

If your profile is allowed to open the app and has a current PIN, the four boxes appear automatically. Select your profile if needed, type your PIN and press **Return** or click **Unlock**. You can also touch the Touch ID sensor while entering the PIN. Either method can unlock the requested app on its own.

A wrong PIN starts a delay for that profile across all apps. The delay doubles from 2 seconds up to 60 seconds. Other profiles can still authenticate. Only entering the correct PIN for that profile or changing its PIN resets its counter.

![The PIN form opens automatically with Touch ID and a separate Mac password button.](docs/images/unlock-options.png)

Choose **Mac password…** to use the macOS authentication dialog. If it offers Touch ID first, choose **Use Mac password** there. Enter your Mac password only in the system dialog. **Cancel** leaves the requested app locked.

![The PIN window with three filled boxes. Touch ID remains available.](docs/images/enter-pin.png)

## Everyday settings

| To do this | Choose |
| --- | --- |
| Start Brave Guard when you log in | **Settings → Open at login** |
| Switch between English and Vietnamese | **Settings → Language** |
| Follow your Mac’s appearance or choose light or dark | **Settings → Appearance → System, Light, or Dark** |
| Test a saved face profile | **Faces → Compare** beside the profile name |

## Troubleshooting

- **An app moved or can’t be verified.** Use **Applications → Add…** to select the trusted copy again. If you have several copies, keep only the intended copy running.
- **The camera doesn’t start.** Check that **Scan my face when a protected app opens** is on. If you previously denied camera access, open Brave Guard’s **Settings**, click **Open camera privacy settings…**, and allow Brave Guard to use the camera.
- **My face stops matching when I move.** Center one face in the frame so both eyes are visible. Move a little closer if prompted. Choose **Faces → Update angles → Circle · 9 angles** and scan at your usual working distance.
- **I don’t see the PIN field, or I’ve forgotten my PIN.** The PIN option appears after an unsuccessful scan if a profile has a four-digit PIN. For a profile with a missing or older six-digit PIN, open Brave Guard with Touch ID or your Mac password and choose **Faces → Set PIN**. Check **Faces → Access** to confirm the profile has permission for this app. To change a current PIN, choose **Faces → PIN**.
- **Brave Guard can’t read my profile after an update.** Choose **Settings → Check profile access…** and follow the Keychain prompt if macOS asks for permission. Settings lists any profiles it still cannot read. Your other readable profiles and their PINs remain available.

## Build from source

The repository includes the Swift source and the face recognition model. The disk image is generated locally in the ignored `build/` folder. The default build uses an ad-hoc signature and produces an app for the architecture of the Mac running the build.

To build it, install Apple’s command line tools with `xcode-select --install` if needed. Open Terminal in the folder containing the `Makefile` and run the following command.

```sh
make dmg
```

Open the resulting `build/BraveGuard.dmg` and follow the installation steps above. Run `make test` for automated checks. In a logged-in desktop session, `make test-multi` opens three temporary test apps and checks independent locking, foreground changes, a real 30-second delay, authentication order, cancellation and wake behavior with simulated authentication. The display may briefly go black during these tests.

To try the nine-angle scan and a fresh camera comparison without saving a profile, run `make test-webcam` and follow the prompts in the test window.

The bundled face recognition model is a Core ML conversion of [OpenCV Zoo SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface). Its [Apache 2.0 license](Resources/SFace/LICENSE) ships with the app. The build uses the included model and requires no Python packages or model download.
