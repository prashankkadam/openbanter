import Foundation

/// Voice settings. Defaults work with nothing set up. If the terminal voice plugin
/// is configured (`~/.config/opencode/cli.json`), its values are used so both behave the same.
struct VoiceSettings {
    var llmEndpoint = "http://localhost:11434/v1"
    var llmModel = "llama3.2"
    var pauseSeconds: Double = 1.5
    var language = "en"
    var kokoroURL = "http://127.0.0.1:8880/v1/audio/speech"
    var kokoroVoice = "af_sky"
    var whisperModelPath = SpeechModel.path

    /// Whether to send as soon as the person sounds finished, without waiting out the whole pause.
    static var autoDetect: Bool {
        get { UserDefaults.standard.bool(forKey: "auto-detect-finished") }
        set { UserDefaults.standard.set(newValue, forKey: "auto-detect-finished") }
    }
    /// Whether the voice helper rewrites what was heard (drops filler words, fixes mishearings) before it is sent.
    /// Off unless chosen: by default the assistant gets the person's words exactly as heard.
    static var tidyWords: Bool {
        get { UserDefaults.standard.bool(forKey: "tidy-words") }
        set { UserDefaults.standard.set(newValue, forKey: "tidy-words") }
    }
    /// How long a pause must be before asking whether the person is done.
    static let autoDetectAfter = 0.9

    /// The pause length chosen in the app's settings, if any. It wins over the config file.
    static var chosenPause: Double? {
        get { UserDefaults.standard.object(forKey: "pause-seconds") as? Double }
        set { UserDefaults.standard.set(newValue, forKey: "pause-seconds") }
    }

    static func load() -> VoiceSettings {
        var settings = fromConfigFile()
        if let pause = chosenPause { settings.pauseSeconds = pause }
        return settings
    }

    private static func fromConfigFile() -> VoiceSettings {
        var settings = VoiceSettings()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let file = home.appendingPathComponent(".config/opencode/cli.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = json["plugins"] as? [[String: Any]],
              let plugin = plugins.first(where: { (($0["package"] as? String) ?? "").contains("opencode-voice") }),
              let options = plugin["options"] as? [String: Any]
        else { return settings }

        if let value = options["endpoint"] as? String { settings.llmEndpoint = value }
        if let value = options["model"] as? String { settings.llmModel = value }
        if let value = options["loopPauseSeconds"] as? Double { settings.pauseSeconds = value }
        if let value = options["loopPauseSeconds"] as? String, let number = Double(value) { settings.pauseSeconds = number }
        if let value = options["sttLanguage"] as? String { settings.language = value }
        return settings
    }
}
