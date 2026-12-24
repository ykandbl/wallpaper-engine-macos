//
//  HTMLStripper.swift
//  Wallpaper Engine for macOS
//
//  Strips HTML tags and decodes the 5 most common HTML entities found
//  in Wallpaper Engine `project.json` properties' `text` fields. Used
//  by `WEPropertyParser` (load-time, once-per-property) for `type=text`
//  static text blocks where authors embed rich HTML markup.
//
//  Design choice (see design.md §4.1): regex-based stripping rather
//  than `NSAttributedString(html:options:...)`. Reasons:
//    1. Pure Foundation — compiles into the SPM test harness (no
//       WebKit / no main-thread requirement / no async init).
//    2. Deterministic, single-digit microseconds per call.
//    3. We discard inline style anyway (bugfix.md Out of Scope #7),
//       so AttributedString's rich-text capabilities are wasted.
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  Validates: bugfix.md §2.1, §2.2, design.md §4.1 / §5 Algorithm 2,
//             Correctness Properties P1, P2, P3.
//
//  No direct ref counterpart: Wallpaper Engine GUI-only behavior;
//  linux-wallpaperengine-ref / kde-wallpaper-plugin-ref do not render
//  a properties panel.
//

import Foundation

public enum HTMLStripper {

    /// Strip HTML tags and decode 5 common entities.
    /// - Parameter raw: Possibly HTML-tagged UTF-8 string.
    /// - Returns: Plain text with tags removed and entities decoded.
    /// - Note: Pure text input (no `<`, no mapped `&xxx;`) returns
    ///   unchanged modulo leading/trailing whitespace trim.
    /// - Note: `<br/>`, `</p>`, `<hr/>` convert to newlines for
    ///   paragraph preservation in `type=text` blocks.
    public static func strip(_ raw: String) -> String {

        var s = raw

        // Step 1: paragraph-style tags → newline (case-insensitive)
        s = brRegex.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n"
        )
        s = pCloseRegex.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n"
        )
        s = hrRegex.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n--\n"
        )

        // Step 2: remove all remaining tags <...>
        s = tagRegex.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: ""
        )

        // Step 3: decode entities. CRITICAL ORDER: &amp; LAST.
        // If decoded first, "&amp;lt;" would become "&lt;" then "<" —
        // a double-decoding bug. Decoding &amp; last keeps it literal
        // until other named entities are resolved.
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&amp;", with: "&")

        // Step 4: collapse ≥3 consecutive newlines to exactly 2 + trim
        s = blankLineRegex.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n\n"
        )
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)

        return s
    }

    // MARK: - Compiled Regexes (cached)

    /// `<br>` / `<br/>` / `<br />` / `<BR/>` etc — case-insensitive,
    /// optional whitespace before `/>`.
    private static let brRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])
    }()

    /// `</p>` only (open `<p>` is consumed by `tagRegex`; we want only
    /// the close to inject the paragraph break).
    private static let pCloseRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"</p\s*>"#, options: [.caseInsensitive])
    }()

    /// `<hr>` / `<hr/>` / `<hr />` etc.
    private static let hrRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"<hr\s*/?>"#, options: [.caseInsensitive])
    }()

    private static let tagRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"<[^>]+>"#)
    }()

    /// Three or more consecutive newlines, collapsed to two.
    private static let blankLineRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"\n{3,}"#)
    }()
}
