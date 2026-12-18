import XCTest
@testable import KongFolio

final class ReadingExcerptReturnTests: XCTestCase {
    func testBackFromAllExcerptsUsesCurrentBookEvenWithIdenticalNames() async {
        let fixture = Release041Tests()
        let a = fixture.record("/甲/论语.pdf")
        let b = fixture.record("/乙/论语.pdf")
        let state = ReadingJournalState(records:[a,b])
        let target = ExcerptReturn(path:"/甲/论语.pdf")
        XCTAssertEqual(target.title,"返回当前pdf的摘录")
        XCTAssertTrue(target.currentOnly)
        let hits = await ReadingSearchWorker.shared.records(state,query:"",notes:false,
            source:target.source,tag:"",removed:false,recent:false)
        XCTAssertEqual(hits.map { $0.libraryID },[ReadingLibraryID.record(a.id)])
        let other = ExcerptReturn(path:"/乙/论语.pdf")
        XCTAssertFalse(other.source.includes(.record(a)))
        XCTAssertTrue(other.source.includes(.record(b)))
        let empty = ExcerptReturn(path:"/丙/论语.pdf")
        XCTAssertFalse(empty.source.includes(.record(a)))
        XCTAssertFalse(empty.source.includes(.record(b)))
        let all = ExcerptReturn(path:nil)
        XCTAssertEqual(all.title,"返回全部摘录")
        XCTAssertFalse(all.currentOnly)
        XCTAssertEqual(all.source,ReadingDeskSourceFilter.all)
    }
}
