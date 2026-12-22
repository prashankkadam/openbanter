import Foundation

/// Voice settings. Defaults work with nothing set up. If the terminal voice plugin
/// is configured (`~/.config/opencode/cli.json`), its values are used so both behave the same.
struct VoiceSettings {
    var llmEndpoint = "http://localhost:11434/v1"
    var llmModel = "llama3.2"
    var pauseSeconds: Double = 1.5
    var language = "en"
    var speakPrompt = VoiceSettings.defaultSpeakPrompt
    var kokoroURL = "http://127.0.0.1:8880/v1/audio/speech"
    var kokoroVoice = "af_sky"
    var whisperModelPath = SpeechModel.path

    /// The pause length chosen in the app's settings, if any. It wins over the config file.
    static var chosenPause: Double? {
        get { UserDefaults.standard.object(forKey: "pause-seconds") as? Double }
        set { UserDefaults.standard.set(newValue, forKey: "pause-seconds") }
    }

    static let defaultSpeakPrompt = """
    You turn a coding assistant's reply into what a person would say out loud to a colleague.

    Rules:
    - Say only the main point, in one or two short plain sentences.
    - Never read code, file paths, commands, lists, tables or links. If the reply is mostly those, say in one sentence what was done and stop.
    - No greeting, no sign-off, no "check your screen", no mention of a session.
    - Plain words. Split code names into words (parseConfig becomes "parse config").

    Output only the spoken text.
    """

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
        if let path = options["ttsAutoPrompt"] as? String {
            let resolved = path.hasPrefix("~") ? home.path + path.dropFirst() : path
            if let text = try? String(contentsOfFile: resolved, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                settings.speakPrompt = text
            }
        }
        return settings
    }
}
