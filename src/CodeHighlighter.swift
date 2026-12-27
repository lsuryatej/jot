import Foundation

/// Finds the comments, strings, numbers and keywords in a fenced code block.
///
/// A scanner, not a parser: it knows how each language writes those four
/// things and nothing else. That is enough to read code by, it cannot fail on
/// half-written code, and a language is one entry in a table. A language it
/// does not know gets no colours at all.
///
/// Works a line at a time and carries what a line leaves open (a block
/// comment, a multi-line string) to the next as a `State`. The editor compares
/// those to tell which lines below an edit need repainting.
enum CodeHighlighter {
    enum Kind: CaseIterable {
        case comment, string, number, keyword
    }

    struct Token: Equatable {
        let kind: Kind
        let range: NSRange
    }

    /// What is still open where a line begins.
    enum State: Equatable {
        case code
        case comment(depth: Int)
        /// Inside the multi-line string with this index in the language's list.
        case string(Int)
        /// Inside an HTML tag, where quotes mean something.
        case tag
    }

    struct Language {
        var keywords: Set<String> = []
        var ignoresCase = false
        var lineComments: [String] = []
        var blockComment: (open: String, close: String)?
        var nestsComments = false
        /// Strings that end where they started, on one line.
        var quotes = "\""
        /// Strings that run over lines. Tried before `quotes`.
        var multilineStrings: [(open: String, close: String)] = []
        /// Quotes in which a backslash is an ordinary character.
        var rawQuotes = ""
        /// `'` is a character literal, so `'a` in Rust is not a string.
        var singleQuoteIsCharacter = false
        /// `#` and quotes count only at the start of a word: `$#` in a shell,
        /// `don't` in YAML.
        var marksStartWords = false
        /// A word with this in front is a keyword: `#include`, `@media`.
        var keywordPrefix: Character?
        /// `name:` is a keyword: YAML keys, CSS properties, JSON names.
        var colonMakesKeyword = false
        /// Letters allowed in a word beyond letters, digits and `_`.
        var wordExtras = ""
        var isMarkup = false
    }

    // MARK: - Scanning

    /// Every token in `code`, for a caller without lines of its own.
    static func tokens(in code: String, language name: String) -> [Token] {
        guard let language = language(named: name) else { return [] }
        let units = Array(code.utf16)
        var tokens: [Token] = []
        var state = State.code
        var start = 0
        units.withUnsafeBufferPointer { units in
            while start < units.count {
                var end = start
                while end < units.count, !CodeFence.isLineBreak(units[end]) { end += 1 }
                state = scan(units, from: start, to: end, language: language, state: state) {
                    tokens.append(Token(kind: $0, range: $1))
                }
                start = end + 1
            }
        }
        return tokens
    }

    /// Scans one line of `units` and returns what it leaves open. Without
    /// `emit` only that is worked out, which skips looking words up.
    static func scan(
        _ units: UnsafeBufferPointer<unichar>,
        from start: Int,
        to end: Int,
        language: Language,
        state: State,
        emit: ((Kind, NSRange) -> Void)? = nil
    ) -> State {
        var state = state
        var index = start

        func matches(_ text: String, at position: Int) -> Bool {
            var position = position
            for unit in text.utf16 {
                guard position < end, units[position] == unit else { return false }
                position += 1
            }
            return true
        }
        func isWord(_ unit: unichar) -> Bool {
            if unit < 128 {
                let lower = unit | 0x20
                return (lower >= 97 && lower <= 122) || (unit >= 48 && unit <= 57) || unit == 95
                    || (!language.wordExtras.isEmpty && language.wordExtras.utf16.contains(unit))
            }
            return true
        }
        func isDigit(_ position: Int) -> Bool {
            position < end && units[position] >= 48 && units[position] <= 57
        }
        func isSpace(_ position: Int) -> Bool { units[position] == 32 || units[position] == 9 }
        func send(_ kind: Kind, _ from: Int) {
            guard index > from else { return }
            emit?(kind, NSRange(location: from, length: index - from))
        }
        /// Whether what ends at `position` is a name with its value after a
        /// colon. A bare word needs a space after the colon, or `http://` and
        /// CSS's `a:hover` would be names.
        func isName(endingAt position: Int, quoted: Bool) -> Bool {
            guard language.colonMakesKeyword else { return false }
            var position = position
            while position < end, isSpace(position) { position += 1 }
            guard position < end, units[position] == 58 else { return false }
            return quoted || position + 1 == end || isSpace(position + 1)
        }

        // Where a comment or string opened on this line began, so its marker
        // and its text come out as one token.
        var opened: Int?
        while index < end {
            let from = opened ?? index
            opened = nil
            switch state {
            case .comment(var depth):
                guard let comment = language.blockComment else { return .code }
                while index < end, depth > 0 {
                    if matches(comment.close, at: index) {
                        depth -= 1
                        index += comment.close.utf16.count
                    } else if language.nestsComments, matches(comment.open, at: index) {
                        depth += 1
                        index += comment.open.utf16.count
                    } else {
                        index += 1
                    }
                }
                send(.comment, from)
                state = depth > 0 ? .comment(depth: depth) : .code
                continue

            case .string(let which):
                guard language.multilineStrings.indices.contains(which) else { return .code }
                let close = language.multilineStrings[which].close
                while index < end, !matches(close, at: index) {
                    index += units[index] == 92 ? 2 : 1
                }
                if index < end {
                    index += close.utf16.count
                    state = .code
                }
                index = min(index, end)
                send(.string, from)
                continue

            case .tag:
                if units[index] == 62 {
                    index += 1
                    send(.keyword, from)
                    state = .code
                } else if units[index] == 34 || units[index] == 39 {
                    let quote = units[index]
                    index += 1
                    while index < end, units[index] != quote { index += 1 }
                    index = min(index + 1, end)
                    send(.string, from)
                } else {
                    index += 1
                }
                continue

            case .code:
                break
            }

            let unit = units[index]
            if unit == 32 || unit == 9 {
                index += 1
                continue
            }

            if let comment = language.blockComment, matches(comment.open, at: index) {
                index += comment.open.utf16.count
                state = .comment(depth: 1)
                opened = from
                continue
            }
            if language.isMarkup {
                // `<name`, `</name`, `<!doctype`: the tag up to its name.
                if unit == 60, index + 1 < end, units[index + 1] == 47 || units[index + 1] == 33 || isWord(units[index + 1]) {
                    index += 2
                    while index < end, isWord(units[index]) || units[index] == 45 || units[index] == 58 { index += 1 }
                    send(.keyword, from)
                    state = .tag
                } else {
                    index += 1
                }
                continue
            }
            if language.lineComments.contains(where: { matches($0, at: index) }),
               !(language.marksStartWords && index > start && !isSpace(index - 1)) {
                index = end
                send(.comment, from)
                continue
            }
            if let which = language.multilineStrings.firstIndex(where: { matches($0.open, at: index) }) {
                index += language.multilineStrings[which].open.utf16.count
                state = .string(which)
                opened = from
                continue
            }
            if language.quotes.utf16.contains(unit), !(language.marksStartWords && index > start && isWord(units[index - 1])) {
                if unit == 39, language.singleQuoteIsCharacter,
                   !(index + 1 < end && units[index + 1] == 92), !(index + 2 < end && units[index + 2] == 39) {
                    index += 1
                    continue
                }
                let isRaw = language.rawQuotes.utf16.contains(unit)
                index += 1
                while index < end, units[index] != unit {
                    index += units[index] == 92 && !isRaw ? 2 : 1
                }
                index = min(index + 1, end)
                send(isName(endingAt: index, quoted: true) ? .keyword : .string, from)
                continue
            }
            if isDigit(index) || (unit == 46 && isDigit(index + 1)) {
                while index < end {
                    if isWord(units[index]) || (units[index] == 46 && isDigit(index + 1)) {
                        index += 1
                    } else if units[index] == 43 || units[index] == 45, units[index - 1] | 0x20 == 101,
                              isDigit(index + 1), !(units[from] == 48 && from + 1 < end && units[from + 1] | 0x20 == 120) {
                        index += 1   // 1e-9, but not 0xe-9
                    } else {
                        break
                    }
                }
                send(.number, from)
                continue
            }
            if let prefix = language.keywordPrefix?.utf16.first, unit == prefix, index + 1 < end, isWord(units[index + 1]) {
                index += 1
                while index < end, isWord(units[index]) { index += 1 }
                send(.keyword, from)
                continue
            }
            if isWord(unit) {
                while index < end, isWord(units[index]) { index += 1 }
                // Looking words up is the slow part, so only when painting.
                guard emit != nil else { continue }
                let word = String(decoding: UnsafeBufferPointer(rebasing: units[from..<index]), as: UTF16.self)
                if language.keywords.contains(language.ignoresCase ? word.lowercased() : word)
                    || isName(endingAt: index, quoted: false) {
                    send(.keyword, from)
                }
                continue
            }
            index += 1
        }
        if let from = opened {
            if case .comment = state { send(.comment, from) } else { send(.string, from) }
        }
        return state
    }

    // MARK: - Languages

    static func language(named name: String) -> Language? {
        languages[aliases[name] ?? name]
    }

    private static let aliases: [String: String] = [
        "js": "javascript", "jsx": "javascript", "mjs": "javascript", "node": "javascript",
        "ts": "javascript", "tsx": "javascript", "typescript": "javascript",
        "py": "python", "python3": "python",
        "jsonc": "json", "json5": "json",
        "htm": "html", "xml": "html", "svg": "html", "vue": "html", "plist": "html",
        "scss": "css", "less": "css",
        "sh": "shell", "bash": "shell", "zsh": "shell", "console": "shell", "terminal": "shell",
        "postgresql": "sql", "postgres": "sql", "mysql": "sql", "sqlite": "sql", "plsql": "sql",
        "golang": "go", "rs": "rust",
        "h": "c", "cpp": "c", "c++": "c", "cc": "c", "cxx": "c", "hpp": "c", "objc": "c", "objective-c": "c",
        "kt": "java", "kts": "java", "kotlin": "java",
        "rb": "ruby", "yml": "yaml",
    ]

    private static func words(_ list: String) -> Set<String> {
        Set(list.split(separator: " ").map(String.init))
    }

    private static let languages: [String: Language] = [
        "swift": Language(
            keywords: words("""
                actor any as associatedtype async await break case catch class consuming continue convenience default defer \
                deinit didSet do else enum extension fallthrough false fileprivate final for func get guard if import in \
                indirect init inout internal is isolated lazy let mutating nil nonisolated open operator optional override \
                package private protocol public repeat required rethrows return self Self set some static struct subscript \
                super switch throw throws true try typealias unowned var weak where while willSet
                """),
            lineComments: ["//"], blockComment: ("/*", "*/"), nestsComments: true,
            multilineStrings: [("\"\"\"", "\"\"\"")], keywordPrefix: "@"
        ),
        "javascript": Language(
            keywords: words("""
                abstract any as async await boolean break case catch class const continue debugger declare default delete do \
                else enum export extends false finally for from function get if implements import in instanceof interface \
                keyof let namespace never new null number of private protected public readonly return satisfies set static \
                string super switch this throw true try type typeof undefined unknown var void while with yield
                """),
            lineComments: ["//"], blockComment: ("/*", "*/"), quotes: "\"'",
            multilineStrings: [("`", "`")], wordExtras: "$"
        ),
        "python": Language(
            keywords: words("""
                False None True and as assert async await break case class continue def del elif else except finally for from \
                global if import in is lambda match nonlocal not or pass raise return self try while with yield
                """),
            lineComments: ["#"], quotes: "\"'",
            multilineStrings: [("\"\"\"", "\"\"\""), ("'''", "'''")], keywordPrefix: "@"
        ),
        "json": Language(
            keywords: words("true false null"),
            lineComments: ["//"], blockComment: ("/*", "*/"), colonMakesKeyword: true
        ),
        "html": Language(blockComment: ("<!--", "-->"), isMarkup: true),
        "css": Language(
            keywords: words("important inherit initial unset revert auto none"),
            // Not `//`: plain CSS has no such comment, and `url(https://…)` does.
            blockComment: ("/*", "*/"), quotes: "\"'", keywordPrefix: "@", colonMakesKeyword: true, wordExtras: "-"
        ),
        "shell": Language(
            keywords: words("""
                alias break case continue do done elif else esac eval exec exit export false fi for function if in local \
                readonly return select set shift source then trap true unset until while
                """),
            lineComments: ["#"], quotes: "\"'", rawQuotes: "'", marksStartWords: true, wordExtras: "-"
        ),
        "sql": Language(
            keywords: words("""
                add all alter and as asc begin between by cascade case check column commit constraint create cross database \
                default delete desc distinct drop else end exists foreign from full group having if in index inner insert into \
                is join key left like limit not null offset on or order outer over partition primary references returning right \
                rollback select set table then transaction trigger truncate union unique update using values view when where \
                with bigint boolean char date decimal float int integer numeric real serial text timestamp varchar
                """),
            ignoresCase: true, lineComments: ["--"], blockComment: ("/*", "*/"), quotes: "\"'", rawQuotes: "\"'"
        ),
        "go": Language(
            keywords: words("""
                any bool break byte case chan const continue default defer else error fallthrough false float32 float64 for \
                func go goto if import int int32 int64 interface iota map nil package range return rune select string struct \
                switch true type uint uint32 uint64 var
                """),
            lineComments: ["//"], blockComment: ("/*", "*/"), quotes: "\"'", multilineStrings: [("`", "`")]
        ),
        "rust": Language(
            keywords: words("""
                as async await bool break char const continue crate dyn else enum extern f32 f64 false fn for i16 i32 i64 i8 \
                if impl in isize let loop match mod move mut pub ref return self Self static str struct super trait true type \
                u16 u32 u64 u8 union unsafe use usize where while
                """),
            lineComments: ["//"], blockComment: ("/*", "*/"), nestsComments: true,
            quotes: "\"'", singleQuoteIsCharacter: true
        ),
        "c": Language(
            keywords: words("""
                alignas alignof auto bool break case catch char class const constexpr const_cast continue decltype default \
                delete do double dynamic_cast else enum explicit extern false final float for friend goto if inline int long \
                mutable namespace new noexcept nullptr operator override private protected public register reinterpret_cast \
                return short signed sizeof static static_assert static_cast struct switch template this throw true try \
                typedef typeid typename union unsigned using virtual void volatile while NULL
                """),
            lineComments: ["//"], blockComment: ("/*", "*/"), quotes: "\"'", keywordPrefix: "#"
        ),
        // Kotlin is close enough to share: its own words are added here.
        "java": Language(
            keywords: words("""
                abstract as assert boolean break by byte case catch char class companion const continue data default do \
                double else enum extends false final finally float for fun if implements import in init inner instanceof int \
                interface internal is lateinit long native new null object open override package private protected public \
                record return sealed short static super suspend switch synchronized this throw throws transient true try \
                typealias val var void volatile when while
                """),
            lineComments: ["//"], blockComment: ("/*", "*/"), quotes: "\"'",
            multilineStrings: [("\"\"\"", "\"\"\"")], keywordPrefix: "@"
        ),
        "ruby": Language(
            keywords: words("""
                alias and begin break case class def do else elsif end ensure extend false for if in include lambda module \
                next nil not or private proc protected public raise redo require require_relative rescue retry return self \
                super then true undef unless until when while yield attr_accessor attr_reader attr_writer
                """),
            // `"#{name}"` never gets here: the string is read first.
            lineComments: ["#"], blockComment: ("=begin", "=end"), quotes: "\"'"
        ),
        "yaml": Language(
            keywords: words("true false null yes no on off"),
            lineComments: ["#"], quotes: "\"'", rawQuotes: "'", singleQuoteIsCharacter: false,
            marksStartWords: true, colonMakesKeyword: true, wordExtras: "-."
        ),
    ]
}
