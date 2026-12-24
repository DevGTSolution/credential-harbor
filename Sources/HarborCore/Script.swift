import Foundation

/// `harbor script FILE`: run options declared in the script itself, on comment lines near the top:
///
///     #!/usr/bin/env zsh
///     # harbor: --env TOKEN={{AI-Api}} --askpass AI-Server
///
/// `#` covers zsh, bash, sh, Python and Ruby; `//` covers JavaScript and Swift scripts.
public enum ScriptHeader {
    /// Options from every `harbor:` line in the first 30 lines, in order.
    public static func options(in text: String) throws -> [String] {
        var options: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(30) {
            var rest = line.drop { $0 == " " || $0 == "\t" }
            guard rest.hasPrefix("#") || rest.hasPrefix("//") else { continue }
            rest = rest.drop { $0 == "#" || $0 == "/" }.drop { $0 == " " || $0 == "\t" }
            guard rest.hasPrefix("harbor:") else { continue }
            options += try ShellWords.split(String(rest.dropFirst("harbor:".count)))
        }
        return options
    }
}

/// Splits a line the way a shell would: spaces separate words; '…' is literal; "…" and \ escape.
public enum ShellWords {
    public static func split(_ line: String) throws -> [String] {
        var words: [String] = [], word = "", inWord = false
        var quote: Character?
        var escaped = false
        for char in line {
            if escaped { word.append(char); escaped = false; inWord = true; continue }
            if let open = quote {
                if char == open { quote = nil }
                else if char == "\\" && open == "\"" { escaped = true }
                else { word.append(char) }
                continue
            }
            switch char {
            case " ", "\t": if inWord { words.append(word); word = ""; inWord = false }
            case "'", "\"": quote = char; inWord = true
            case "\\": escaped = true
            default: word.append(char); inWord = true
            }
        }
        guard quote == nil, !escaped else { throw HarborError.usage("Unclosed quote in harbor: line") }
        if inWord { words.append(word) }
        return words
    }
}
