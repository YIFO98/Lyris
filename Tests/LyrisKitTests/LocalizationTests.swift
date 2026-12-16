import XCTest
@testable import LyrisKit

final class LocalizationTests: XCTestCase {
    override func tearDown() {
        L10n.language = .chinese
    }

    func testSystemLanguagePicksChineseOnlyForChinese() {
        XCTAssertEqual(L10n.language(forPreferred: ["zh-Hans-US", "en-US"]), .chinese)
        XCTAssertEqual(L10n.language(forPreferred: ["zh-Hant-TW"]), .chinese)
        XCTAssertEqual(L10n.language(forPreferred: ["yue-Hant-HK"]), .chinese)
        XCTAssertEqual(L10n.language(forPreferred: ["en-US", "zh-Hans-US"]), .english)
        XCTAssertEqual(L10n.language(forPreferred: ["ja-JP"]), .english)
        XCTAssertEqual(L10n.language(forPreferred: []), .chinese)
    }

    func testTrFollowsTheLanguageAndEvaluatesOnlyOneSide() {
        var evaluated: [String] = []
        func side(_ text: String) -> String { evaluated.append(text); return text }
        XCTAssertEqual(tr(side("暂停"), side("Pause")), "暂停")
        L10n.language = .english
        XCTAssertEqual(tr(side("暂停"), side("Pause")), "Pause")
        XCTAssertEqual(evaluated, ["暂停", "Pause"])
    }

    func testTitlesComeOutInEnglish() {
        L10n.language = .english
        XCTAssertEqual(TranslationStyle.poetic.title, "Poetic, rhymed")
        XCTAssertEqual(HotkeyAction.toggleLyrics.title, "Show / hide lyrics")
        XCTAssertEqual(ListeningTimeRange.last7Days.title, "Last 7 Days")
        XCTAssertEqual(ListeningSourceFilter.all.title, "All")
        XCTAssertEqual(ListeningSortOrder.mostPlayed.title, "Most Played")
        XCTAssertEqual(ListeningHistoryExportFormat.markdown.title, "Markdown Playlist (.md)")
        XCTAssertEqual(ListeningExportPostAction.keep.title, "Export and keep records")
    }

    /// Names written to disk must not change with the interface language.
    func testStoredServiceNamesStayAndOnlyTheirDisplayChanges() {
        let qwen = "openai:https://dashscope-intl.aliyuncs.com/compatible-mode/v1|qwen-plus"
        L10n.language = .english
        XCTAssertEqual(TranslationIdentity.serviceName(of: qwen), "通义千问")
        XCTAssertEqual(TranslationIdentity.serviceName(of: "apple:en"), "系统翻译")
        XCTAssertEqual(TranslationIdentity.displayName(of: qwen), "Qwen · qwen-plus")
        XCTAssertEqual(LyricsDocument.manualSource, "本地导入")
        XCTAssertEqual(L10n.service(LyricsDocument.manualSource), "Imported")
        L10n.language = .chinese
        XCTAssertEqual(TranslationIdentity.displayName(of: qwen), "通义千问 · qwen-plus")
        XCTAssertEqual(L10n.service("系统翻译"), "系统翻译")
    }
}
