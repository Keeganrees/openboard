import AppKit

/// What a piece of code is, for its color. Colors only, from the system palette, like Xcode's default
/// theme: keywords pink, strings red, numbers indigo, types purple, calls teal, comments gray.
enum CodeToken {
    case keyword, constant, type, function, string, number, comment, attribute, tag, property, inserted, deleted

    var color: NSColor {
        switch self {
        case .keyword: .systemPink
        case .constant, .number: .systemIndigo
        case .type: .systemPurple
        case .function: .systemTeal
        case .string: .systemRed
        case .comment: .secondaryLabelColor
        case .attribute: .systemBrown
        case .tag: .systemBlue
        case .property: .systemOrange
        case .inserted: .systemGreen
        case .deleted: .systemRed
        }
    }
}

/// How one language reads: its words and the shape of its strings and comments. Enough to color it,
/// not to parse it.
struct CodeLanguage {
    var keywords: Set<String> = []
    var constants: Set<String> = ["true", "false", "null"]
    var types: Set<String> = []
    var lineComments: [String] = ["//"]
    var blockComment: (open: String, close: String)? = ("/*", "*/")
    var nestedComments = false
    /// Characters that open a string.
    var quotes = "\"'"
    /// Quotes whose strings may run over several lines.
    var multilineQuotes = ""
    /// Python's `"""` and `'''`.
    var tripleQuotes = false
    /// Rust: `r#"…"#`, `b"…"`, `'c'` as a character and `'a` as a lifetime.
    var rust = false
    /// JavaScript and TypeScript: `${…}` in template strings and regular expressions.
    var script = false
    /// JSX tags (JavaScript, JSX, TSX; not plain TypeScript, where `<T>x` is a cast).
    var jsx = false
    /// Python's `f"…"`, `r"…"`, `b"…"`.
    var stringPrefixes = false
    /// HTML, XML, SVG, and Vue: the whole block is markup.
    var markup = false
    /// `@decorator` (or `@media` in CSS).
    var decorators = false
    /// C's `#include` and `#define`.
    var preprocessor = false
    /// `$name` (shell, PHP, Perl).
    var variables = false
    /// Words may hold `-` (CSS, Lisp).
    var dashedWords = false
    var caseInsensitive = false
    /// A key at the start of a line (YAML, TOML, CSS properties): the first group is colored.
    var keys: NSRegularExpression?
    /// A string followed by `:` is a key (JSON).
    var stringKeys = false
    /// `+` and `-` lines (diffs).
    var diff = false
    /// After these words, the next name is a function's (`fn`, `def`) or a type's (`struct`, `class`).
    var functionIntroducers: Set<String> = []
    var typeIntroducers: Set<String> = []
    /// Spaces a Tab inserts in a code block.
    var indent = 4
}

/// Colors code by language. It scans a whole block at once, so comments, strings, and JSX can run
/// over several lines; unknown languages get a generic reading that still colors strings, numbers,
/// comments, calls, and common keywords.
enum CodeHighlighter {
    typealias Token = (range: NSRange, kind: CodeToken)

    /// The tokens of `code` in `language` (a fence's label, any case, or `""` to guess).
    static func tokens(in code: String, language name: String) -> [Token] {
        let key = name + "\u{0}" + code
        if let cached = cache[key] { return cached }
        let language = language(named: name.isEmpty ? (guess(code) ?? "") : name)
        let tokens = CodeScanner(code, language: language).run()
        if cache.count > 64 { cache.removeAll() }
        cache[key] = tokens
        return tokens
    }

    /// Restyling runs on every key press and caret move; blocks that didn't change come from here.
    private static var cache: [String: [Token]] = [:]

    static func language(named name: String) -> CodeLanguage {
        let name = name.lowercased().trimmingCharacters(in: .whitespaces)
        return languages[aliases[name] ?? name] ?? generic
    }

    /// The spaces Tab inserts in a block of `language`.
    static func indent(for name: String) -> Int { language(named: name).indent }

    // MARK: Languages

    nonisolated private static func words(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }
    nonisolated private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    private static let aliases: [String: String] = [
        "rs": "rust", "react": "tsx", "typescriptreact": "tsx", "javascriptreact": "jsx", "js": "javascript",
        "mjs": "javascript", "cjs": "javascript", "node": "javascript", "ts": "typescript", "mts": "typescript",
        "py": "python", "python3": "python", "golang": "go", "kt": "kotlin", "kts": "kotlin", "cs": "csharp", "c#": "csharp",
        "cpp": "c", "c++": "c", "cc": "c", "h": "c", "hpp": "c", "objc": "c", "objective-c": "c", "rb": "ruby",
        "sh": "shell", "bash": "shell", "zsh": "shell", "fish": "shell", "console": "shell", "terminal": "shell",
        "shellscript": "shell", "yml": "yaml", "xml": "html", "svg": "html", "vue": "html", "svelte": "html",
        "htm": "html", "scss": "css", "less": "css", "sass": "css", "jsonc": "json", "json5": "json",
        "patch": "diff", "ini": "toml", "conf": "toml", "dockerfile": "docker", "postgres": "sql", "mysql": "sql",
        "sqlite": "sql", "psql": "sql", "proto": "protobuf", "gql": "graphql", "ex": "elixir", "exs": "elixir",
        "hs": "haskell", "zig": "zig", "dart": "dart", "lua": "lua", "php": "php", "scala": "kotlin", "java": "java",
    ]

    private static let jsKeywords = "const let var function return if else for of in while do switch case default break continue new class extends super import from export as async await try catch finally throw typeof instanceof void delete yield this static get set"
    private static let tsKeywords = " interface type enum implements readonly public private protected abstract declare namespace keyof infer is satisfies"
    private static let jsTypes = "string number boolean any unknown never object symbol bigint Array Promise Record Partial Readonly Map Set Date Error JSX React"

    private static let generic = CodeLanguage(
        keywords: words("if else elif for while do return function func fn def class struct enum interface import export from let const var public private static new try catch finally throw switch case default break continue in of and or not is as with use mod impl match type where package"),
        constants: words("true false null nil None True False undefined"),
        lineComments: ["//", "#"],
        quotes: "\"'`",
        decorators: true,
        functionIntroducers: words("fn function func def fun"),
        typeIntroducers: words("class struct enum interface trait type")
    )

    private static let languages: [String: CodeLanguage] = {
        let javascript = CodeLanguage(
            keywords: words(jsKeywords),
            constants: words("true false null undefined NaN Infinity"),
            types: words(jsTypes),
            quotes: "\"'`", multilineQuotes: "`", script: true, jsx: true, decorators: true,
            functionIntroducers: words("function"), typeIntroducers: words("class extends new"), indent: 2
        )
        var typescript = javascript
        typescript.keywords = words(jsKeywords + tsKeywords)
        typescript.typeIntroducers = words("class extends implements new interface type enum")
        typescript.jsx = false
        let rust = CodeLanguage(
            keywords: words("as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while yield union macro_rules"),
            constants: words("true false None"),
            types: words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box Rc Arc RefCell Cell HashMap HashSet BTreeMap BTreeSet Self Mutex"),
            nestedComments: true, quotes: "\"'", multilineQuotes: "\"", rust: true,
            functionIntroducers: words("fn"), typeIntroducers: words("struct enum trait type union")
        )
        let swift = CodeLanguage(
            keywords: words("let var func if else guard return struct class enum protocol extension import for in while repeat switch case default break continue init deinit throw throws rethrows try catch async await static private public internal fileprivate open some any where as is inout mutating nonmutating final override lazy weak unowned defer do subscript typealias associatedtype convenience required indirect actor nonisolated isolated get set willSet didSet self Self super"),
            constants: words("true false nil"),
            types: words("Int Double Float String Bool Character Array Dictionary Set Optional Any AnyObject Void"),
            nestedComments: true, quotes: "\"", multilineQuotes: "", tripleQuotes: true, decorators: true,
            functionIntroducers: words("func"), typeIntroducers: words("struct class enum protocol extension actor typealias")
        )
        let python = CodeLanguage(
            keywords: words("def class return if elif else for while in import from as with try except finally raise and or not is lambda yield pass break continue async await global nonlocal assert del match case self cls"),
            constants: words("True False None"),
            types: words("int float str bool list dict set tuple bytes object type"),
            lineComments: ["#"], blockComment: nil, tripleQuotes: true, stringPrefixes: true, decorators: true,
            functionIntroducers: words("def"), typeIntroducers: words("class")
        )
        let go = CodeLanguage(
            keywords: words("func package import var const type struct interface map chan go defer return if else for range switch case default break continue fallthrough select goto"),
            constants: words("true false nil iota"),
            types: words("int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr float32 float64 complex64 complex128 string bool byte rune error any"),
            quotes: "\"'`", multilineQuotes: "`",
            functionIntroducers: words("func"), typeIntroducers: words("type")
        )
        let java = CodeLanguage(
            keywords: words("public private protected class interface extends implements static final abstract void new return if else for while do switch case default break continue try catch finally throw throws import package this super instanceof synchronized volatile transient native enum record var yield sealed permits"),
            types: words("int long short byte char float double boolean String Object Integer Long List Map Set"),
            decorators: true, typeIntroducers: words("class interface enum record extends implements new")
        )
        let kotlin = CodeLanguage(
            keywords: words("fun val var class object interface data sealed enum annotation companion override open abstract private public protected internal return if else when for while do in is as try catch finally throw import package this super suspend inline reified by lateinit init constructor typealias trait def extends with match case"),
            constants: words("true false null"),
            types: words("Int Long Double Float String Boolean Unit Any List Map Set Array"),
            quotes: "\"'", tripleQuotes: true, decorators: true,
            functionIntroducers: words("fun def"), typeIntroducers: words("class object interface trait")
        )
        let csharp = CodeLanguage(
            keywords: words("using namespace class struct interface enum record public private protected internal static readonly const void new return if else for foreach in while do switch case default break continue try catch finally throw this base var async await get set init override virtual abstract sealed partial is as out ref params where yield lock"),
            types: words("int long short byte char float double decimal bool string object dynamic Task List Dictionary"),
            decorators: false, typeIntroducers: words("class struct interface enum record new")
        )
        let c = CodeLanguage(
            keywords: words("auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while class public private protected virtual template typename namespace using new delete this operator friend explicit constexpr nullptr override final noexcept try catch throw"),
            constants: words("true false NULL nullptr"),
            types: words("size_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t bool std string vector map"),
            preprocessor: true, typeIntroducers: words("struct class enum union typedef")
        )
        let ruby = CodeLanguage(
            keywords: words("def end class module if elsif else unless do while until for in return require require_relative yield begin rescue ensure then case when and or not self super lambda proc attr_accessor attr_reader attr_writer private protected public"),
            constants: words("true false nil"),
            lineComments: ["#"], blockComment: nil, decorators: false,
            functionIntroducers: words("def"), typeIntroducers: words("class module"), indent: 2
        )
        let shell = CodeLanguage(
            keywords: words("if then else elif fi for do done while until case esac function return export local in select readonly declare unset source alias exit"),
            constants: words("true false"),
            types: words("echo cd ls cat grep sed awk git npm npx pnpm yarn cargo rustup brew sudo mkdir rm cp mv curl make docker kubectl"),
            lineComments: ["#"], blockComment: nil, multilineQuotes: "\"'", variables: true, indent: 2
        )
        let sql = CodeLanguage(
            keywords: words("select from where insert into update set delete create table alter drop join left right inner outer full cross on as and or not is in order by group having limit offset values primary key foreign references distinct union all case when then else end index view begin commit rollback transaction default unique check returning with exists between like"),
            constants: words("null true false"),
            types: words("int integer bigint smallint text varchar char boolean real double float numeric decimal date timestamp blob json jsonb uuid serial"),
            lineComments: ["--"], caseInsensitive: true, indent: 2
        )
        let yaml = CodeLanguage(
            constants: words("true false null yes no on off ~"),
            lineComments: ["#"], blockComment: nil,
            keys: regex(#"^[ \t]*-?[ \t]*([\w./-]+|"[^"\n]*"|'[^'\n]*')[ \t]*:(?=\s|$)"#), indent: 2
        )
        let toml = CodeLanguage(
            constants: words("true false"),
            lineComments: ["#", ";"], blockComment: nil, tripleQuotes: true,
            keys: regex(#"^[ \t]*([\w.-]+|\[\[?[^\]\n]+\]\]?)[ \t]*(?==|$)"#)
        )
        let json = CodeLanguage(constants: words("true false null"), lineComments: ["//"], quotes: "\"", stringKeys: true, indent: 2)
        let css = CodeLanguage(
            keywords: words("important inherit initial unset none auto"),
            constants: [], lineComments: ["//"], decorators: true, dashedWords: true,
            keys: regex(#"^[ \t]*([\w-]+)[ \t]*:(?!:)(?=[^{\n]*(;|$))"#), indent: 2
        )
        let html = CodeLanguage(lineComments: [], blockComment: ("<!--", "-->"), markup: true, indent: 2)
        let diff = CodeLanguage(constants: [], lineComments: [], blockComment: nil, diff: true)
        let php = CodeLanguage(
            keywords: words("function return if else elseif for foreach while do switch case default break continue class interface trait extends implements new public private protected static const use namespace try catch finally throw echo print require include as fn match readonly"),
            constants: words("true false null TRUE FALSE NULL"),
            lineComments: ["//", "#"], variables: true,
            functionIntroducers: words("function fn"), typeIntroducers: words("class interface trait new extends implements")
        )
        let lua = CodeLanguage(
            keywords: words("and break do else elseif end for function goto if in local not or repeat return then until while"),
            constants: words("true false nil"), lineComments: ["--"], blockComment: ("--[[", "]]"),
            functionIntroducers: words("function"), indent: 2
        )
        let dart = CodeLanguage(
            keywords: words("abstract as async await break case catch class const continue default do else enum export extends extension external factory final finally for get if implements import in is late library mixin new on operator part required rethrow return set show static super switch sync this throw try typedef var void while with yield"),
            constants: words("true false null"),
            types: words("int double num String bool List Map Set Future Stream Widget dynamic"),
            tripleQuotes: true, decorators: true, typeIntroducers: words("class extends implements with new enum mixin"), indent: 2
        )
        let elixir = CodeLanguage(
            keywords: words("def defp defmodule defstruct defimpl defprotocol defmacro do end if else unless case cond with fn when in and or not import alias require use receive try rescue catch after raise"),
            constants: words("true false nil"), lineComments: ["#"], blockComment: nil, tripleQuotes: true, decorators: true,
            functionIntroducers: words("def defp defmacro"), typeIntroducers: words("defmodule"), indent: 2
        )
        let haskell = CodeLanguage(
            keywords: words("module where import qualified as hiding data type newtype class instance deriving let in case of if then else do forall"),
            constants: words("True False Nothing"), lineComments: ["--"], blockComment: ("{-", "-}"), nestedComments: true, quotes: "\"",
            indent: 2
        )
        let zig = CodeLanguage(
            keywords: words("const var fn pub return if else while for switch break continue defer errdefer try catch struct enum union error comptime inline export extern test orelse and or unreachable usingnamespace"),
            constants: words("true false null undefined"),
            types: words("u8 u16 u32 u64 usize i8 i16 i32 i64 isize f32 f64 bool void anyerror type"),
            quotes: "\"'", functionIntroducers: words("fn")
        )
        let graphql = CodeLanguage(
            keywords: words("query mutation subscription fragment on type input enum interface union scalar schema extend implements directive"),
            constants: words("true false null"), lineComments: ["#"], blockComment: nil, quotes: "\"", tripleQuotes: true, decorators: true,
            variables: true, typeIntroducers: words("type input enum interface union scalar on"), indent: 2
        )
        let protobuf = CodeLanguage(
            keywords: words("syntax package import option message enum service rpc returns repeated optional required oneof map reserved stream"),
            types: words("double float int32 int64 uint32 uint64 sint32 sint64 fixed32 fixed64 bool string bytes"),
            typeIntroducers: words("message enum service"), indent: 2
        )
        let docker = CodeLanguage(
            keywords: words("FROM RUN CMD LABEL EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL HEALTHCHECK SHELL AS"),
            constants: [], lineComments: ["#"], blockComment: nil, variables: true
        )
        let makefile = CodeLanguage(
            keywords: words("ifeq ifneq ifdef ifndef else endif include define endef export override"),
            constants: [], lineComments: ["#"], blockComment: nil, variables: true,
            keys: regex(#"^([\w./%-]+)[ \t]*:(?!=)"#)
        )
        var jsx = javascript
        jsx.indent = 2
        var tsx = typescript
        tsx.jsx = true
        tsx.indent = 2
        return [
            "javascript": javascript, "jsx": jsx, "typescript": typescript, "tsx": tsx, "rust": rust, "swift": swift,
            "python": python, "go": go, "java": java, "kotlin": kotlin, "csharp": csharp, "c": c, "ruby": ruby,
            "shell": shell, "sql": sql, "yaml": yaml, "toml": toml, "json": json, "css": css, "html": html,
            "diff": diff, "php": php, "lua": lua, "dart": dart, "elixir": elixir, "haskell": haskell, "zig": zig,
            "graphql": graphql, "protobuf": protobuf, "docker": docker, "makefile": makefile,
        ]
    }()

    // MARK: Guessing

    /// The likely language of unlabeled code, from telltale words; `nil` when nothing stands out.
    static func guess(_ code: String) -> String? {
        let sample = String(code.prefix(4000))
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["), sample.contains("\":") { return "json" }
        if trimmed.hasPrefix("diff --git") || trimmed.hasPrefix("@@ ") || trimmed.hasPrefix("--- a/") { return "diff" }
        if trimmed.hasPrefix("<!") || trimmed.hasPrefix("<?xml") || (trimmed.hasPrefix("<") && sample.contains("</") && !sample.contains("return")) { return "html" }
        if trimmed.hasPrefix("#!/") || trimmed.hasPrefix("$ ") { return "shell" }
        var best: (name: String, score: Int)?
        for (name, signs) in signs {
            let score = signs.reduce(0) { total, sign in
                total + (sign.pattern.firstMatch(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) != nil ? sign.weight : 0)
            }
            if score > (best?.score ?? 2) { best = (name, score) }
        }
        return best?.name
    }

    private static let signs: [(String, [(pattern: NSRegularExpression, weight: Int)])] = {
        func sign(_ pattern: String, _ weight: Int = 2) -> (NSRegularExpression, Int) { (regex(pattern), weight) }
        return [
            ("rust", [sign(#"\bfn\s+\w+\s*[<(]"#, 3), sign(#"\blet\s+mut\b"#, 3), sign(#"\bimpl\b"#), sign(#"\w+!\("#), sign(#"#\[derive"#, 3), sign(#"&self\b|&mut\b"#, 3), sign(#"\buse\s+(std|crate)::"#, 3), sign(#"->\s*\w"#, 1), sign(#"\bpub\s+(fn|struct|enum)\b"#, 3), sign(#"::"#, 1)]),
            ("tsx", [sign(#"\bimport\s+.*\bfrom\s+['"]react['"]"#, 4), sign(#"\buse(State|Effect|Memo|Ref|Callback|Context)\b"#, 3), sign(#"\bclassName="#, 3), sign(#"return\s*\(\s*$|return\s+<"#, 3), sign(#"</\w+>|/>"#, 2), sign(#":\s*(string|number|boolean)\b"#, 2), sign(#"\binterface\s+\w+"#, 2)]),
            ("typescript", [sign(#":\s*(string|number|boolean|void)\b"#, 3), sign(#"\binterface\s+\w+\s*\{"#, 3), sign(#"\btype\s+\w+\s*="#, 3), sign(#"\b(const|let)\s+\w+"#, 1), sign(#"=>"#, 1), sign(#"\bexport\s+(default\s+)?(function|const|class)\b"#, 2)]),
            ("javascript", [sign(#"\b(const|let|var)\s+\w+\s*="#, 2), sign(#"\bfunction\b"#, 2), sign(#"=>"#, 1), sign(#"console\.log|require\(|module\.exports"#, 3), sign(#"\bdocument\.|\bwindow\."#, 3)]),
            ("python", [sign(#"^\s*def\s+\w+\(.*\)\s*(->.*)?:\s*$"#, 4), sign(#"^\s*(from\s+\w+\s+)?import\s+\w+"#, 1), sign(#"\bself\b"#, 1), sign(#"^\s*(elif|except)\b"#, 3), sign(#"\bprint\("#, 1), sign(#"^\s*class\s+\w+.*:\s*$"#, 3)]),
            ("swift", [sign(#"\bfunc\s+\w+"#, 3), sign(#"\bguard\s+let\b|\bif\s+let\b"#, 3), sign(#"\bimport\s+(SwiftUI|Foundation|UIKit|AppKit)\b"#, 4), sign(#"@(State|Binding|Published|MainActor)\b"#, 3), sign(#"\bvar\s+body\s*:\s*some\s+View"#, 4)]),
            ("go", [sign(#"^\s*package\s+\w+"#, 4), sign(#"\bfunc\s+(\(\w+\s+\*?\w+\)\s*)?\w+\("#, 3), sign(#":="#, 2), sign(#"\bfmt\.\w+"#, 3)]),
            ("sql", [sign(#"(?i)\bselect\b[\s\S]*\bfrom\b"#, 4), sign(#"(?i)\bcreate\s+table\b"#, 4), sign(#"(?i)\binsert\s+into\b"#, 4), sign(#"(?i)\bupdate\s+\w+\s+set\b"#, 4)]),
            ("css", [sign(#"^[\s.#\w:,>-]+\{\s*$"#, 2), sign(#"^\s*[\w-]+\s*:\s*[^;]+;\s*$"#, 2), sign(#"@media\b"#, 3)]),
            ("shell", [sign(#"^\s*(sudo|npm|npx|pnpm|yarn|cargo|brew|git|cd|ls|echo|export|curl|docker)\b"#, 3), sign(#"\$\{?\w+\}?"#, 1), sign(#"\|\s*(grep|sed|awk)\b"#, 3)]),
            ("yaml", [sign(#"^[\w-]+:\s*$"#, 2), sign(#"^\s+[\w-]+:\s+\S"#, 1), sign(#"^\s*-\s+[\w-]+:"#, 2)]),
            ("c", [sign(#"^\s*#include\s*[<"]"#, 5), sign(#"\b(int|void)\s+main\s*\("#, 4), sign(#"\bstd::"#, 3)]),
            ("java", [sign(#"\bpublic\s+(static\s+)?(class|void)\b"#, 4), sign(#"System\.out\.print"#, 4)]),
            ("ruby", [sign(#"^\s*def\s+\w+[^:(]*$"#, 2), sign(#"^\s*end\s*$"#, 3), sign(#"\bputs\b"#, 2), sign(#"\bdo\s*\|\w+\|"#, 3)]),
        ]
    }()
}

/// One pass over a block of code, in UTF-16 units like `NSString`, collecting colored ranges.
private final class CodeScanner {
    private let s: [unichar]
    private let language: CodeLanguage
    private var i = 0
    private var tokens: [CodeHighlighter.Token] = []
    private let text: NSString

    /// What came last, to tell `<` a tag from less-than and `/` a pattern from division.
    private enum Last: Equatable { case start, word, keyword(String), value, closer, punctuation(unichar) }
    private var last = Last.start
    /// The next name after `fn` or `class`.
    private var pendingName: CodeToken?

    init(_ code: String, language: CodeLanguage) {
        text = code as NSString
        s = Array(code.utf16)
        self.language = language
    }

    func run() -> [CodeHighlighter.Token] {
        if language.diff {
            scanDiff()
        } else if language.markup {
            scanMarkup(until: s.count)
        } else {
            scanCode(until: s.count, closingBrace: false)
        }
        if let keys = language.keys {
            for match in keys.matches(in: text as String, range: NSRange(location: 0, length: s.count)) where match.range(at: 1).location != NSNotFound {
                let key = match.range(at: 1)
                // A key inside a comment stays a comment.
                if !tokens.contains(where: { $0.kind == .comment && NSLocationInRange(key.location, $0.range) }) {
                    tokens.append((key, .property))
                }
            }
        }
        return tokens
    }

    // MARK: Helpers

    private func at(_ index: Int) -> unichar { index < s.count && index >= 0 ? s[index] : 0 }
    private func emit(_ start: Int, _ end: Int, _ kind: CodeToken) {
        if end > start { tokens.append((NSRange(location: start, length: end - start), kind)) }
    }
    private func matches(_ literal: String, at index: Int) -> Bool {
        var offset = 0
        for unit in literal.utf16 {
            if at(index + offset) != unit { return false }
            offset += 1
        }
        return true
    }
    private func isLetter(_ c: unichar) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127
    }
    private func isDigit(_ c: unichar) -> Bool { c >= 48 && c <= 57 }
    private func isWordPart(_ c: unichar) -> Bool {
        isLetter(c) || isDigit(c) || (c == 36 && language.script) || (c == 45 && language.dashedWords)
    }
    private func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }
    private func nextNonSpace(from index: Int) -> unichar {
        var j = index
        while j < s.count, s[j] == 32 || s[j] == 9 { j += 1 }
        return at(j)
    }
    private func lineEnd(from index: Int) -> Int {
        var j = index
        while j < s.count, s[j] != 10 { j += 1 }
        return j
    }
    private func atLineStart(_ index: Int) -> Bool {
        var j = index - 1
        while j >= 0, s[j] == 32 || s[j] == 9 { j -= 1 }
        return j < 0 || s[j] == 10
    }
    private func ch(_ c: Character) -> unichar { c.utf16.first! }

    // MARK: Code

    /// Scans code up to `end`, or up to an unmatched `}` when `closingBrace` (a `${…}` or a JSX `{…}`),
    /// leaving `i` on that brace.
    private func scanCode(until end: Int, closingBrace: Bool) {
        var depth = 0
        while i < end {
            let c = s[i]
            if isSpace(c) { i += 1; continue }
            if closingBrace {
                if c == ch("{") { depth += 1 } else if c == ch("}") {
                    if depth == 0 { return }
                    depth -= 1
                }
            }
            if let block = language.blockComment, matches(block.open, at: i) { blockComment(block); continue }
            if lineComment() { continue }
            if language.preprocessor, c == ch("#"), atLineStart(i) {
                let start = i
                i += 1
                while i < end, isLetter(s[i]) { i += 1 }
                emit(start, i, .attribute)
                last = .punctuation(c)
                continue
            }
            if language.rust, c == ch("#"), at(i + 1) == ch("[") || (at(i + 1) == ch("!") && at(i + 2) == ch("[")) {
                rustAttribute()
                continue
            }
            if language.tripleQuotes, c == ch("\"") || c == ch("'"), at(i + 1) == c, at(i + 2) == c {
                tripleString(c)
                continue
            }
            if language.rust, c == ch("'") { rustQuote(); continue }
            if language.quotes.utf16.contains(c) { string(from: i, quote: c, prefix: 0); continue }
            if isDigit(c) || (c == ch(".") && isDigit(at(i + 1)) && !isWordPart(at(i - 1))) { number(); continue }
            if isLetter(c) || (c == ch("$") && language.script) { word(); continue }
            if c == ch("@"), language.decorators, isLetter(at(i + 1)) {
                let start = i
                i += 1
                while i < end, isWordPart(s[i]) || s[i] == ch(".") { i += 1 }
                emit(start, i, .attribute)
                last = .word
                continue
            }
            if c == ch("$"), language.variables { variable(); continue }
            if c == ch("#"), language.dashedWords, isHexDigit(at(i + 1)) {
                // A CSS color.
                let start = i
                i += 1
                while i < end, isWordPart(s[i]) { i += 1 }
                emit(start, i, .number)
                last = .value
                continue
            }
            if language.jsx, c == ch("<"), canStartTag(), jsxElement() { last = .closer; continue }
            if language.script, c == ch("/"), canStartPattern() { pattern(); continue }
            i += 1
            last = c == ch(")") || c == ch("]") || c == ch("}") ? .closer : .punctuation(c)
            if c != ch("<"), c != ch("*"), c != ch("&") { pendingName = nil }
        }
    }

    private func isHexDigit(_ c: unichar) -> Bool {
        isDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
    }

    private func lineComment() -> Bool {
        for marker in language.lineComments where matches(marker, at: i) {
            // `#` starts a comment only at a line's start or after a space: `a#b` and `$#` aren't one.
            if marker == "#", i > 0, !isSpace(s[i - 1]), s[i - 1] != ch(";") { continue }
            if marker == "--", language.blockComment.map({ matches($0.open, at: i) }) == true { continue }
            let end = lineEnd(from: i)
            emit(i, end, .comment)
            i = end
            return true
        }
        return false
    }

    private func blockComment(_ block: (open: String, close: String)) {
        let start = i
        let open = block.open.utf16.count, close = block.close.utf16.count
        i += open
        var depth = 1
        while i < s.count {
            if language.nestedComments, matches(block.open, at: i) {
                depth += 1
                i += open
            } else if matches(block.close, at: i) {
                depth -= 1
                i += close
                if depth == 0 { break }
            } else {
                i += 1
            }
        }
        emit(start, min(i, s.count), .comment)
    }

    private func rustAttribute() {
        let start = i
        var depth = 0
        while i < s.count, s[i] != 10 {
            if s[i] == ch("[") { depth += 1 }
            if s[i] == ch("]") {
                depth -= 1
                if depth == 0 { i += 1; break }
            }
            i += 1
        }
        emit(start, i, .attribute)
        last = .closer
    }

    /// `'c'` or `'\n'` is a character; `'a` (no closing quote right after) is a lifetime or label.
    private func rustQuote() {
        let start = i
        if at(i + 1) == ch("\\") {
            var j = i + 2
            while j < s.count, j < i + 12, s[j] != ch("'"), s[j] != 10 { j += 1 }
            if at(j) == ch("'") {
                i = j + 1
                emit(start, i, .string)
                last = .value
                return
            }
        }
        // A character may be a surrogate pair.
        for width in [1, 2] where at(i + 1 + width) == ch("'") && at(i + 1) != ch("'") {
            i += 2 + width
            emit(start, i, .string)
            last = .value
            return
        }
        if isLetter(at(i + 1)) {
            i += 1
            while i < s.count, isWordPart(s[i]) { i += 1 }
            emit(start, i, .keyword)
            last = .word
            return
        }
        i += 1
        last = .punctuation(ch("'"))
    }

    private func tripleString(_ quote: unichar) {
        let start = i
        i += 3
        while i < s.count {
            if s[i] == ch("\\") { i += 2; continue }
            if s[i] == quote, at(i + 1) == quote, at(i + 2) == quote { i += 3; break }
            i += 1
        }
        emit(start, min(i, s.count), .string)
        last = .value
    }

    /// A string from `start` (where a prefix like `r`, `b`, or `f` may begin) whose quote is at `i`.
    private func string(from start: Int, quote: unichar, prefix hashes: Int) {
        let multiline = language.multilineQuotes.utf16.contains(quote) || hashes > 0
        let raw = hashes > 0 || (start < i && (s[start] == ch("r") || s[start] == ch("R")) && language.rust)
        var segment = start
        i += 1
        while i < s.count {
            let c = s[i]
            if c == ch("\\"), !raw { i += 2; continue }
            if c == 10, !multiline { break }
            if c == quote {
                var closing = 0
                while closing < hashes, at(i + 1 + closing) == ch("#") { closing += 1 }
                if closing == hashes {
                    i += 1 + hashes
                    break
                }
            }
            // `${…}` in a template string is code.
            if language.script, quote == ch("`"), c == ch("$"), at(i + 1) == ch("{") {
                emit(segment, i, .string)
                let open = i
                i += 2
                emit(open, i, .keyword)
                scanCode(until: s.count, closingBrace: true)
                if i < s.count {
                    emit(i, i + 1, .keyword)
                    i += 1
                }
                segment = i
                continue
            }
            i += 1
        }
        let end = min(i, s.count)
        if language.stringKeys, nextNonSpace(from: end) == ch(":") {
            emit(segment, end, .property)
        } else {
            emit(segment, end, .string)
        }
        last = .value
    }

    private func number() {
        let start = i
        let hex = s[i] == ch("0") && (at(i + 1) == ch("x") || at(i + 1) == ch("X"))
        i += 1
        while i < s.count {
            let c = s[i]
            if isWordPart(c) && c != ch("$") && c != ch("-") {
                i += 1
            } else if c == ch("."), isDigit(at(i + 1)) {
                i += 1
            } else if !hex, c == ch("+") || c == ch("-"), s[i - 1] == ch("e") || s[i - 1] == ch("E"), isDigit(at(i + 1)) {
                i += 1
            } else {
                break
            }
        }
        emit(start, i, .number)
        last = .value
    }

    private func variable() {
        let start = i
        i += 1
        if at(i) == ch("{") {
            while i < s.count, s[i] != ch("}"), s[i] != 10 { i += 1 }
            if at(i) == ch("}") { i += 1 }
        } else if isLetter(at(i)) {
            while i < s.count, isWordPart(s[i]) { i += 1 }
        } else if i < s.count, s[i] != 32, s[i] != 10 {
            i += 1
        }
        emit(start, i, .property)
        last = .value
    }

    private func word() {
        let start = i
        i += 1
        while i < s.count, isWordPart(s[i]) {
            // `a-b` in CSS is one word, but not `a--` or a trailing dash.
            if s[i] == ch("-"), !isLetter(at(i + 1)) { break }
            i += 1
        }
        let name = text.substring(with: NSRange(location: start, length: i - start))
        let next = at(i)

        // String prefixes: Rust's r"…", r#"…"#, b"…"; Python's f"…", r"…", b"…".
        if language.rust, ["r", "b", "br"].contains(name) {
            var hashes = 0
            while at(i + hashes) == ch("#") { hashes += 1 }
            if at(i + hashes) == ch("\"") {
                i += hashes
                string(from: start, quote: ch("\""), prefix: hashes)
                return
            }
            if name == "b", next == ch("'") {
                rustQuote()
                emit(start, start + 1, .string)
                return
            }
        }
        if language.stringPrefixes, name.count <= 2,
           Set(name.lowercased()).isSubset(of: ["f", "r", "b", "u"]), next == ch("\"") || next == ch("'") {
            if at(i + 1) == next, at(i + 2) == next {
                tripleString(next)
                emit(start, i, .string)
            } else {
                string(from: start, quote: next, prefix: 0)
            }
            return
        }

        let key = language.caseInsensitive ? name.lowercased() : name
        var kind: CodeToken?
        if let pending = pendingName, !language.keywords.contains(key) {
            kind = pending
            pendingName = nil
        } else if language.rust, next == ch("!"), at(i + 1) != ch("=") {
            // A macro: `println!`, `vec!`.
            i += 1
            kind = .attribute
        } else if language.keywords.contains(key) {
            kind = .keyword
            if language.functionIntroducers.contains(key) { pendingName = .function }
            if language.typeIntroducers.contains(key) { pendingName = .type }
        } else if language.constants.contains(key) {
            kind = .constant
        } else if language.types.contains(key) {
            kind = .type
        } else if next == ch("(") || (next == ch(":") && at(i + 1) == ch(":") && at(i + 2) == ch("<")) {
            kind = .function
        } else if let first = name.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first), !language.caseInsensitive {
            let isConstant = name.count > 1 && name == name.uppercased() && name.contains(where: \.isLetter)
            kind = isConstant ? .constant : .type
        }
        if let kind { emit(start, i, kind) }
        if kind != .function, kind != .type { pendingName = kind == .keyword ? pendingName : nil }
        last = kind == .keyword ? .keyword(key) : .word
    }

    // MARK: Script

    private static let tagLeadingKeywords: Set<String> = ["return", "yield", "default", "else", "case", "await", "in", "of", "do"]

    /// `<` begins a JSX tag after an operator, an open bracket, or `return`, and when a name or `>`
    /// follows; after a name it's less-than or a generic (`Array<string>`).
    private func canStartTag() -> Bool {
        let next = at(i + 1)
        guard isLetter(next) || next == ch(">") else { return false }
        switch last {
        case .start: return true
        case let .keyword(word): return Self.tagLeadingKeywords.contains(word)
        case let .punctuation(c): return "(,=:[!&|?{};>".utf16.contains(c)
        case .word, .value, .closer: return false
        }
    }

    private func canStartPattern() -> Bool {
        guard at(i + 1) != ch("/"), at(i + 1) != ch("*") else { return false }
        switch last {
        case .start: return true
        case let .keyword(word): return ["return", "typeof", "case", "in", "of", "yield", "await"].contains(word)
        case let .punctuation(c): return "(,=:[!&|?{};+-*%<>~^".utf16.contains(c)
        case .word, .value, .closer: return false
        }
    }

    private func pattern() {
        let start = i
        i += 1
        var inClass = false
        while i < s.count, s[i] != 10 {
            let c = s[i]
            if c == ch("\\") { i += 2; continue }
            if c == ch("[") { inClass = true } else if c == ch("]") { inClass = false } else if c == ch("/"), !inClass {
                i += 1
                while i < s.count, isLetter(s[i]) { i += 1 }
                emit(start, i, .string)
                last = .value
                return
            }
            i += 1
        }
        // No closing slash on the line: it was division after all.
        i = start + 1
        last = .punctuation(ch("/"))
    }

    /// A JSX element with its attributes and children, or `false` (with nothing taken) when the `<`
    /// turns out not to start one, like a TypeScript generic `<T,>`.
    private func jsxElement() -> Bool {
        let start = i, mark = tokens.count
        func giveUp() -> Bool {
            tokens.removeSubrange(mark...)
            i = start
            return false
        }
        i += 1
        if at(i) == ch(">") {
            // A fragment, `<>…</>`.
            i += 1
            jsxChildren()
            return true
        }
        let nameStart = i
        while i < s.count, isWordPart(s[i]) || s[i] == ch(".") || s[i] == ch(":") || s[i] == ch("-") { i += 1 }
        let name = text.substring(with: NSRange(location: nameStart, length: i - nameStart))
        guard !name.isEmpty else { return giveUp() }
        emit(nameStart, i, isComponent(name) ? .type : .tag)
        while i < s.count {
            let c = s[i]
            if isSpace(c) { i += 1; continue }
            if c == ch("/"), at(i + 1) == ch(">") { i += 2; return true }
            if c == ch(">") {
                // `<T extends X>(…)` is a generic arrow function, not a tag.
                if nextNonSpace(from: i + 1) == ch("(") { return giveUp() }
                i += 1
                jsxChildren()
                return true
            }
            if c == ch("{") {
                i += 1
                scanCode(until: s.count, closingBrace: true)
                if i < s.count { i += 1 }
                continue
            }
            if matches("//", at: i) || matches("/*", at: i) {
                if !lineComment(), let block = language.blockComment { blockComment(block) }
                continue
            }
            guard isLetter(c) else { return giveUp() }
            let attribute = i
            while i < s.count, isWordPart(s[i]) || s[i] == ch("-") || s[i] == ch(":") { i += 1 }
            emit(attribute, i, .property)
            while i < s.count, s[i] == 32 || s[i] == 9 { i += 1 }
            guard at(i) == ch("=") else { continue }
            i += 1
            while i < s.count, isSpace(s[i]) { i += 1 }
            let quote = at(i)
            if quote == ch("\"") || quote == ch("'") {
                let value = i
                i += 1
                while i < s.count, s[i] != quote { i += 1 }
                i = min(i + 1, s.count)
                emit(value, i, .string)
            } else if quote == ch("{") {
                i += 1
                scanCode(until: s.count, closingBrace: true)
                if i < s.count { i += 1 }
            }
        }
        return true
    }

    private func isComponent(_ name: String) -> Bool {
        name.contains(".") || name.first.map { $0.isUppercase } == true
    }

    /// An element's children up to its closing tag: text, nested elements, and `{…}` code.
    private func jsxChildren() {
        while i < s.count {
            let c = s[i]
            if c == ch("<"), at(i + 1) == ch("/") {
                i += 2
                let nameStart = i
                while i < s.count, s[i] != ch(">"), s[i] != 10 { i += 1 }
                let name = text.substring(with: NSRange(location: nameStart, length: i - nameStart)).trimmingCharacters(in: .whitespaces)
                emit(nameStart, nameStart + (name as NSString).length, isComponent(name) ? .type : .tag)
                if i < s.count, s[i] == ch(">") { i += 1 }
                return
            }
            if c == ch("<") {
                if !jsxElement() { i += 1 }
                continue
            }
            if c == ch("{") {
                i += 1
                scanCode(until: s.count, closingBrace: true)
                if i < s.count { i += 1 }
                continue
            }
            i += 1
        }
    }

    // MARK: Markup

    private func scanMarkup(until end: Int) {
        while i < end {
            if matches("<!--", at: i) {
                let start = i
                while i < end, !matches("-->", at: i) { i += 1 }
                i = min(i + 3, end)
                emit(start, i, .comment)
                continue
            }
            if s[i] == ch("&") {
                let start = i
                var j = i + 1
                while j < end, j < i + 10, isWordPart(s[j]) || s[j] == ch("#") { j += 1 }
                if at(j) == ch(";") {
                    i = j + 1
                    emit(start, i, .constant)
                    continue
                }
            }
            guard s[i] == ch("<"), isLetter(at(i + 1)) || at(i + 1) == ch("/") || at(i + 1) == ch("!") || at(i + 1) == ch("?") else {
                i += 1
                continue
            }
            let closing = at(i + 1) == ch("/")
            i += closing || at(i + 1) == ch("!") || at(i + 1) == ch("?") ? 2 : 1
            let nameStart = i
            while i < end, isWordPart(s[i]) || s[i] == ch("-") || s[i] == ch(":") || s[i] == ch(".") { i += 1 }
            let name = text.substring(with: NSRange(location: nameStart, length: i - nameStart)).lowercased()
            emit(nameStart, i, .tag)
            while i < end, s[i] != ch(">") {
                let c = s[i]
                if c == ch("\"") || c == ch("'") {
                    let start = i
                    i += 1
                    while i < end, s[i] != c { i += 1 }
                    i = min(i + 1, end)
                    emit(start, i, .string)
                } else if isLetter(c) {
                    let start = i
                    while i < end, !isSpace(s[i]), s[i] != ch("="), s[i] != ch(">"), s[i] != ch("/") { i += 1 }
                    emit(start, i, .property)
                } else {
                    i += 1
                }
            }
            i = min(i + 1, end)
            // A <script> or <style> holds code of its own.
            if !closing, name == "script" || name == "style" {
                let close = "</" + name
                var j = i
                while j < end, !matches(close, at: j), !matches(close.uppercased(), at: j) { j += 1 }
                let inner = CodeScanner(text.substring(with: NSRange(location: i, length: j - i)), language: CodeHighlighter.language(named: name == "script" ? "javascript" : "css"))
                for token in inner.run() {
                    tokens.append((NSRange(location: token.range.location + i, length: token.range.length), token.kind))
                }
                i = j
            }
        }
    }

    // MARK: Diff

    private func scanDiff() {
        while i < s.count {
            let end = lineEnd(from: i)
            let line = text.substring(with: NSRange(location: i, length: end - i))
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                emit(i, end, .keyword)
            } else if line.hasPrefix("@@") {
                emit(i, end, .tag)
            } else if line.hasPrefix("+") {
                emit(i, end, .inserted)
            } else if line.hasPrefix("-") {
                emit(i, end, .deleted)
            }
            i = end + 1
        }
    }
}
