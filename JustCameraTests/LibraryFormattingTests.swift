import Testing
@testable import TestCamera

struct LibraryFormattingTests {
    @Test(arguments: [
        (0, "файлов"), (1, "файл"), (2, "файла"), (4, "файла"), (5, "файлов"),
        (11, "файлов"), (12, "файлов"), (14, "файлов"), (21, "файл"), (22, "файла"),
        (101, "файл"), (111, "файлов"), (1004, "файла")
    ])
    func filesWordUsesRussianPlural(count: Int, word: String) {
        #expect(LibraryGridModel.filesWord(count) == word)
    }

    @Test func sizeTextSwitchesToGigabytesAtOneGB() {
        #expect(LibraryGridModel.sizeText(0) == "0мб")
        #expect(LibraryGridModel.sizeText(1_499_999) == "1мб")
        #expect(LibraryGridModel.sizeText(1_500_000) == "2мб")
        #expect(LibraryGridModel.sizeText(999_000_000) == "999мб")
        #expect(LibraryGridModel.sizeText(1_000_000_000) == "1гб")
        #expect(LibraryGridModel.sizeText(2_600_000_000) == "3гб")
    }

    @Test func infoShowsHoursLikeTheRestOfTheApp() {
        let info = MediaFileInfo(pixelSize: nil, byteCount: nil, format: "MP4", duration: 4530.7)
        #expect(info.lines == ["Формат: MP4", "Длительность: 1:15:30"])
    }
}
