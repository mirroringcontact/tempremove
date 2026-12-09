import Testing
@testable import TestCamera

struct LibraryFormattingTests {
    @Test(arguments: [
        (0, "файлов"), (1, "файл"), (2, "файла"), (4, "файла"), (5, "файлов"),
        (11, "файлов"), (12, "файлов"), (14, "файлов"), (21, "файл"), (22, "файла"),
        (101, "файл"), (111, "файлов"), (1004, "файла")
    ])
    func filesWordUsesRussianPlural(count: Int, word: String) {
        #expect(VideoLibraryViewController.filesWord(count) == word)
    }

    @Test func sizeTextSwitchesToGigabytesAtOneGB() {
        #expect(VideoLibraryViewController.sizeText(0) == "0мб")
        #expect(VideoLibraryViewController.sizeText(1_499_999) == "1мб")
        #expect(VideoLibraryViewController.sizeText(1_500_000) == "2мб")
        #expect(VideoLibraryViewController.sizeText(999_000_000) == "999мб")
        #expect(VideoLibraryViewController.sizeText(1_000_000_000) == "1гб")
        #expect(VideoLibraryViewController.sizeText(2_600_000_000) == "3гб")
    }
}
