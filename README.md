# Whisplet

Local dictation and meeting notes for Apple silicon Macs and iPhone, with an iOS keyboard extension. The Mac app uses SwiftUI and AppKit. The phone and extension use SwiftUI and UIKit.

Download the source or fork this repository to build your own copy. The first launch guides you through model setup. Choose what to install and use dictation offline after setup.

**Contributions are welcome.** Open a pull request to suggest a change. Automated builds are off. Maintainers choose which changes to review and test. Please leave out signing details, personal data, recordings and model weights.

## Build on a Mac

Use an Apple silicon Mac, Xcode 27.1 or later, XcodeGen, Git and a recent CMake. The setup scripts can obtain a pinned CMake with Python 3 if needed. Network access is needed for initial dependency and model setup.

Run `script/build-mac.sh` from the checkout. This generates the project, builds the app and packages the pinned llama.cpp helper. The default signature is local and ad hoc. To use your own installed development identity, set `WHISPLET_CODE_SIGN_IDENTITY` before building. Use a stable identity to keep microphone and Accessibility grants across rebuilds.

The app is at `build/Mac/Build/Products/Debug/Whisplet.app`. Open Models for guided downloads or import compatible files already on your Mac.

Microphone permission enables recording. Accessibility permission lets the Mac app post a paste to a focused text field. A protected field or an app that cannot be verified may prevent insertion. Check the local history for recovery. The community build uses a separate application support directory.

## Build for your own iPhone

Use a Mac with Xcode 27.1 or newer, XcodeGen and a connected iPhone. The app targets iOS 17 and later. The Duo side controls require the newer SDK. Each friend can build and sign their own copy. No App Store submission or signing files from the project owner are needed.

1. Sign in with your Apple Account in Xcode Settings. Pair the phone, trust the computer and [enable Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) when prompted.
2. Before generating the project, use your editor’s project-wide replacement in the `ios` folder to change `org.example.whisplet` to your own unique reverse-domain prefix. Make the replacement in `project.yml`, `App/Info.plist`, `App/Whisplet.entitlements` and `Shared/SessionExchange.swift`. Keep the existing suffixes. Your keyboard identifier must begin with the app identifier and end in `.keyboard`. Both targets need the same App Group, including the leading `group.`.
3. From the project root, run `script/prepare-ios-llama.sh` and then `xcodegen generate --spec ios/project.yml`. Open `ios/WhispletIOS.xcodeproj` in Xcode.
4. Under Signing & Capabilities on **both WhispletIOS and WhispletKeyboard**, select your own team, use automatic signing and check the matching [App Group](https://developer.apple.com/documentation/xcode/configuring-app-groups). The group lets the app and keyboard exchange a dictation locally. Keep any personal configuration out of pull requests.
5. Select the WhispletIOS scheme, choose your iPhone and click Run. Open the app, follow setup, and enable the Whisplet keyboard in iOS Settings. Enable Full Access for the keyboard to share data with the app. On supported devices, keyboard dictation can also use Apple’s on-device speech service.

Apple lists App Groups in its [iOS capability table](https://developer.apple.com/help/account/reference/supported-capabilities-ios/). [Personal Team provisioning](https://developer.apple.com/help/account/basics/about-your-developer-account/) expires after seven days. Use the same team and identifiers to rebuild and reinstall from Xcode. Personal builds are intended for use on your own devices.

## Choose your models

On Mac, open **Models** in the sidebar. On iPhone, use the Models step during setup or open **Settings → On-device models**. Choose one speech model. Add cleanup or meeting features if you use them. Review the total before tapping **Download and install**.

| Choice | Download | When to use it |
| --- | ---: | --- |
| [Parakeet TDT 0.6B v3](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) | 496 MB | Recommended for everyday dictation in 25 languages. |
| Parakeet v3 Compact | 349 MB | Same languages with a smaller 4-bit encoder. Requires iOS 18 or macOS 15 or later. Accuracy may differ. |
| [S1-mini by Superwhisper](https://huggingface.co/superwhisper/s1-mini-GGUF) | 484 MB | Optional English text cleanup. Leave this off for a plain transcript. |
| [Speaker separation](https://huggingface.co/FluidInference/diar-streaming-sortformer-coreml) | 98 MB | Adds speaker labels to meetings. The extra pass for larger groups needs a further 22 MB on first use. |
| [Gemma 4 E4B](https://huggingface.co/google/gemma-4-E4B-it-qat-q4_0-gguf) | 5.15 GB | Optional Mac summaries and transforms. iPhone uses its own local summary method. |

Downloads come from the model providers. Whisplet checks the files before use. Keep enough free space for the replacement while the current model remains installed. If a download fails, check the connection and available storage, then retry. Models work offline after setup. The iPhone keyboard can also use Apple’s separate on-device speech service.

The app source contains references to specific releases. Each model keeps its own terms. Parakeet v3 is a Core ML conversion by FluidInference of [NVIDIA Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3), under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Compact uses the upstream four-bit encoder under the standard local filename. See the [S1-mini license](https://huggingface.co/superwhisper/s1-mini-GGUF/blob/main/LICENSE) for its naming requirement and the [speaker model notices](app/Whisplet/Resources/Licenses/Meeting-Speaker-Model.txt) for speaker attribution. Google publishes the Gemma release linked above under Apache 2.0.

## Meetings and privacy

Calendar access is optional. Whisplet reads events only after permission and never writes events. Tell everyone before recording. On iPhone, capture the room or import audio. On Mac, use the remote meeting mode for microphone and system audio. Audio and text stay in a device-local library. Sharing an export is an explicit choice.

Speaker names and summaries can be wrong. Check important details against the recording. The optional second pass can assign more speakers. Review the new labels before naming them. Use Restore previous version repeatedly to cycle through earlier transcripts, summaries and speaker names. They share the same recording.

### Optional vocabulary recognition on Mac

The Dictionary can download an additional 103 MB [Parakeet CTC vocabulary model](https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml/tree/accdafd8cf8a2ff1cabe3c11e54416b405d409aa). FluidInference converted the [NVIDIA model](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m) for Core ML. The [pinned model card](https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml/blob/accdafd8cf8a2ff1cabe3c11e54416b405d409aa/README.md) lists CC BY 4.0 in its metadata and Apache 2.0 in its license section. Whisplet downloads it unmodified on request and preserves that card. The model is separate from this repository.

## License and dependencies

Whisplet’s application code is available under the [MIT License](LICENSE). Retain the copyright and license notice when you redistribute it. This repository contains source code only. It includes no personal libraries, development credentials or pretrained weights.

The manifests pin FluidAudio and the build scripts pin llama.cpp. Font, software and model notices are included alongside their resources. The speaker downloader retains the upstream license and notices. Third-party code, fonts and model weights are governed by their own terms. Model access and redistribution permissions are separate from the application source.

The Whisplet logo, app icons, Home banner and microphone illustration were created for this project. The logo uses a generated design. The MIT license covers the project artwork as well as the application code, subject to third-party rights.

The cleanup prompt follows the format published for S1-mini by Superwhisper. See its [license](app/Whisplet/Resources/Licenses/S1-mini-LICENSE.txt) and [notice](app/Whisplet/Resources/Licenses/S1-mini-NOTICE.txt).
