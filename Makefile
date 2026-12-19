BUILD := build
APP := $(BUILD)/Brave Guard.app
SWIFT := xcrun swiftc -swift-version 5 -target $(shell uname -m)-apple-macosx13.0 -module-cache-path $(BUILD)/ModuleCache
SOURCES := $(wildcard Sources/*.swift)

FACE_MODEL := $(BUILD)/SFace.mlmodelc
MODEL_DATA := $(FACE_MODEL)/coremldata.bin

.PHONY: all test
all: $(BUILD)/app.stamp

$(BUILD)/app.stamp: $(SOURCES) $(MODEL_DATA) Resources/SFace/LICENSE Resources/Info.plist Resources/BraveGuard.icns $(wildcard Resources/*.lproj/InfoPlist.strings) Makefile
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	$(SWIFT) -O -parse-as-library $(SOURCES) -o "$(APP)/Contents/MacOS/BraveGuard"
	cp Resources/Info.plist "$(APP)/Contents/Info.plist"
	cp -R Resources/*.lproj "$(APP)/Contents/Resources/"
	ditto "$(FACE_MODEL)" "$(APP)/Contents/Resources/SFace.mlmodelc"
	cp Resources/SFace/LICENSE "$(APP)/Contents/Resources/SFace-LICENSE"
	cp Resources/BraveGuard.icns "$(APP)/Contents/Resources/"
	plutil -lint "$(APP)/Contents/Info.plist"
	codesign --force --sign - "$(APP)"
	codesign --verify --strict "$(APP)"
	touch "$@"

$(MODEL_DATA): Resources/SFace/SFace.mlmodel Tools/CompileModel.swift
	mkdir -p "$(BUILD)"
	xcrun swift -module-cache-path $(BUILD)/ModuleCache Tools/CompileModel.swift "$<" "$(FACE_MODEL)"
	test -s "$@"

test: $(BUILD)/access-tests $(BUILD)/face-tests $(BUILD)/camera-delivery-tests
	$(BUILD)/access-tests
	$(BUILD)/face-tests
	$(BUILD)/camera-delivery-tests

$(BUILD)/camera-delivery-tests: Tests/CameraDeliveryTests.swift Sources/FaceCamera.swift Sources/FramePacer.swift Sources/FaceAnalyzer.swift Sources/EnrollmentEncoder.swift Sources/FacePrint.swift Sources/FacePIN.swift Sources/InterfacePreferences.swift Sources/AngleEnrollment.swift Makefile
	mkdir -p "$(BUILD)"
	$(SWIFT) -parse-as-library $(filter %.swift,$^) -o "$@"

$(BUILD)/face-tests: Sources/FacePrint.swift Sources/FacePIN.swift Sources/InterfacePreferences.swift Sources/AngleEnrollment.swift Sources/FramePacer.swift Tests/FaceTests.swift Makefile
	mkdir -p "$(BUILD)"
	$(SWIFT) -parse-as-library Sources/FacePrint.swift Sources/FacePIN.swift Sources/InterfacePreferences.swift Sources/AngleEnrollment.swift Sources/FramePacer.swift Tests/FaceTests.swift -o "$@"

$(BUILD)/distance-probe: $(MODEL_DATA) Tests/DistanceProbe.swift Sources/FaceAnalyzer.swift Sources/EnrollmentEncoder.swift Sources/FacePrint.swift Sources/FacePIN.swift Sources/AngleEnrollment.swift Sources/InterfacePreferences.swift Makefile
	mkdir -p "$(BUILD)"
	$(SWIFT) -O -parse-as-library $(filter %.swift,$^) -o "$@"

$(BUILD)/enrollment-photo-probe: $(MODEL_DATA) Tests/EnrollmentPhotoProbe.swift Sources/FaceAnalyzer.swift Sources/EnrollmentEncoder.swift Sources/FacePrint.swift Sources/FacePIN.swift Sources/AngleEnrollment.swift Sources/InterfacePreferences.swift Makefile
	mkdir -p "$(BUILD)"
	$(SWIFT) -O -parse-as-library $(filter %.swift,$^) -o "$@"

$(BUILD)/access-tests: Sources/AccessState.swift Tests/AccessTests.swift Makefile
	mkdir -p "$(BUILD)"
	$(SWIFT) -parse-as-library Sources/AccessState.swift Tests/AccessTests.swift -o "$@"

# Requires a logged-in desktop and existing Screen Recording permission for the invoking terminal.
$(BUILD)/window-probe: Tests/WindowProbe.swift $(filter-out Sources/Main.swift,$(SOURCES))
	mkdir -p "$(BUILD)"
	$(SWIFT) -parse-as-library $^ -o "$@"

$(BUILD)/probe-bundle.stamp: $(BUILD)/window-probe Resources/Info.plist
	mkdir -p "$(BUILD)/WindowProbe.app/Contents/MacOS"
	cp $(BUILD)/window-probe "$(BUILD)/WindowProbe.app/Contents/MacOS/WindowProbe"
	cp Resources/Info.plist "$(BUILD)/WindowProbe.app/Contents/Info.plist"
	plutil -replace CFBundleIdentifier -string local.javis.BraveGuardProbe "$(BUILD)/WindowProbe.app/Contents/Info.plist"
	plutil -replace CFBundleExecutable -string WindowProbe "$(BUILD)/WindowProbe.app/Contents/Info.plist"
	codesign --force --sign - "$(BUILD)/WindowProbe.app"
	touch "$@"

.PHONY: dmg
dmg: $(BUILD)/BraveGuard.dmg

$(BUILD)/BraveGuard.dmg: $(BUILD)/app.stamp
	@set -eu; stage=$$(mktemp -d "$(BUILD)/dmg.XXXXXX"); \
	trap 'rm -rf "$$stage"' EXIT; \
	ditto "$(APP)" "$$stage/Brave Guard.app"; \
	ln -s /Applications "$$stage/Applications"; \
	hdiutil create -quiet -volname "Brave Guard" -srcfolder "$$stage" -format UDZO -ov "$@"
	hdiutil verify "$@"

# Run the bundled probe in a desktop session. It uses an isolated Keychain service.
$(BUILD)/SettingsProbe.app/Contents/MacOS/SettingsProbe: Tests/SettingsProbe.swift $(filter-out Sources/Main.swift,$(SOURCES)) Resources/Info.plist
	mkdir -p "$(BUILD)/SettingsProbe.app/Contents/MacOS"
	$(SWIFT) -parse-as-library $(filter %.swift,$^) -o "$@"
	cp Resources/Info.plist "$(BUILD)/SettingsProbe.app/Contents/Info.plist"
	plutil -replace CFBundleIdentifier -string local.javis.SettingsProbe "$(BUILD)/SettingsProbe.app/Contents/Info.plist"
	plutil -replace CFBundleExecutable -string SettingsProbe "$(BUILD)/SettingsProbe.app/Contents/Info.plist"
	codesign --force --sign - "$(BUILD)/SettingsProbe.app"

$(BUILD)/unlock-probe: Tests/UnlockProbe.swift $(filter-out Sources/Main.swift,$(SOURCES)) | $(BUILD)/BrowserFixture.app/Contents/MacOS/BrowserFixture
	mkdir -p "$(BUILD)"
	$(SWIFT) -parse-as-library $^ -o "$@"

$(BUILD)/BrowserFixture.app/Contents/MacOS/BrowserFixture: Tests/BrowserFixture.swift Resources/Info.plist
	mkdir -p "$(@D)"
	$(SWIFT) -parse-as-library "$<" -o "$@"
	cp Resources/Info.plist "$(BUILD)/BrowserFixture.app/Contents/Info.plist"
	plutil -replace CFBundleIdentifier -string local.javis.GuardBrowserFixture "$(BUILD)/BrowserFixture.app/Contents/Info.plist"
	plutil -replace CFBundleExecutable -string BrowserFixture "$(BUILD)/BrowserFixture.app/Contents/Info.plist"
	codesign --force --sign - "$(BUILD)/BrowserFixture.app"

$(BUILD)/embedded-touch-probe: Tests/EmbeddedTouchProbe.swift $(filter-out Sources/Main.swift,$(SOURCES))
	mkdir -p "$(BUILD)"
	$(SWIFT) -parse-as-library $^ -o "$@"

WEBCAM_PROBE := $(BUILD)/WebcamEnrollmentProbe.app/Contents
$(WEBCAM_PROBE)/MacOS/WebcamEnrollmentProbe: Tests/WebcamEnrollmentProbe.swift $(filter-out Sources/Main.swift,$(SOURCES)) $(MODEL_DATA) Resources/Info.plist Makefile
	mkdir -p "$(WEBCAM_PROBE)/MacOS" "$(WEBCAM_PROBE)/Resources"
	$(SWIFT) -O -parse-as-library $(filter %.swift,$^) -o "$@"
	cp Resources/Info.plist "$(WEBCAM_PROBE)/Info.plist"
	plutil -replace CFBundleIdentifier -string local.javis.WebcamEnrollmentProbe "$(WEBCAM_PROBE)/Info.plist"
	plutil -replace CFBundleExecutable -string WebcamEnrollmentProbe "$(WEBCAM_PROBE)/Info.plist"
	plutil -replace CFBundleDisplayName -string "Brave Guard Camera Test" "$(WEBCAM_PROBE)/Info.plist"
	ditto "$(FACE_MODEL)" "$(WEBCAM_PROBE)/Resources/SFace.mlmodelc"
	codesign --force --sign - "$(BUILD)/WebcamEnrollmentProbe.app"

.PHONY: test-webcam
test-webcam: $(WEBCAM_PROBE)/MacOS/WebcamEnrollmentProbe
	"$<"

.PHONY: test-multi
test-multi: $(BUILD)/multi-probe
	"$<"

$(BUILD)/multi-probe: Tests/MultiAppProbe.swift $(filter-out Sources/Main.swift,$(SOURCES)) Makefile | $(BUILD)/BrowserFixture.app/Contents/MacOS/BrowserFixture
	$(SWIFT) -parse-as-library $(filter %.swift,$^) -o "$@"
	@set -eu; for label in A B C; do \
		app="$(BUILD)/Fixture$$label.app"; \
		ditto "$(BUILD)/BrowserFixture.app" "$$app"; \
		plutil -replace CFBundleIdentifier -string "local.javis.Fixture$$label" "$$app/Contents/Info.plist"; \
		plutil -replace CFBundleName -string "Fixture$$label" "$$app/Contents/Info.plist"; \
		plutil -replace CFBundleDisplayName -string "Fixture$$label" "$$app/Contents/Info.plist"; \
		codesign --force --sign - "$$app"; \
	done
