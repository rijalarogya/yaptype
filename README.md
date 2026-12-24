# Yaptype

[Download Yaptype for Mac](https://github.com/rijalarogya/yaptype/releases/latest/download/Yaptype.dmg) · Apple Silicon · macOS 14 or later

Yaptype turns speech into text on your Mac. You can dictate into other apps, record notes, or transcribe audio and video files. Your audio stays on your Mac. No account is required.

## Get started

1. Open the DMG and drag Yaptype into Applications.
2. Open Yaptype from Applications. Allow Microphone access to record and Accessibility access to type in other apps.
3. Download a speech model. Large v3 Turbo is recommended.
4. Click where you want the text. Hold **Right Option** while you speak, then release it. You can also tap once to start and again to finish.

Press **Esc** to cancel. If the text doesn’t appear, open **History** to copy it.

The download is not notarized by Apple. If macOS blocks it, review the warning in **System Settings → Privacy & Security**. Choose **Open Anyway** only if you trust the download.

## Models and privacy

Yaptype uses [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) for transcription. It stores [Whisper models](https://huggingface.co/argmaxinc/whisperkit-coreml) and history in `~/Library/Application Support/Yaptype/`.

Optional text cleanup uses Apple Intelligence when available, a downloaded Qwen model, or built-in rules. Yaptype runs without the App Sandbox and collects no telemetry.

## Build from source

With Xcode installed, open `Yaptype.xcodeproj` or run these commands from the project folder.

```sh
make build
make test
YAPTYPE_CODESIGN_IDENTITY=- make dmg
```

The last command creates an ad hoc signed disk image at `dist/Yaptype.dmg`.

## License

Yaptype uses the [MIT license](LICENSE). The models have their own licenses.
