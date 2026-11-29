import Foundation
import Testing
@testable import DigUpKit

@Suite struct PeopleTests {
    @Test func namesCorrectionsAndIgnoredGroups() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PeopleTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try IndexStore(directory: folder)
        try store.db.execute("""
            INSERT INTO files(id,path,kind,size,mtime,inode,device) VALUES
                (1,'/test/a.jpg','image',10,1,1,1),(2,'/test/b.jpg','image',10,1,2,1);
            CREATE TABLE people_groups(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT,status TEXT DEFAULT 'unknown',review_after REAL DEFAULT 0);
            CREATE TABLE people_faces(id INTEGER PRIMARY KEY,file INTEGER REFERENCES files(id) ON DELETE CASCADE,
                group_id INTEGER REFERENCES people_groups(id),time REAL,embedding BLOB,thumb BLOB,quality REAL,manual INTEGER DEFAULT 0);
            CREATE TABLE people_scans(file INTEGER PRIMARY KEY,mtime REAL,size INTEGER,version TEXT,error TEXT);
            INSERT INTO people_scans VALUES(1,1,10,'test',NULL),(2,1,10,'test',NULL);
            INSERT INTO people_groups(id) VALUES(1),(2);
            INSERT INTO people_faces VALUES(1,1,1,NULL,X'00',X'01',1,0),(2,2,2,NULL,X'00',X'02',1,0);
            """)
        try PeopleStore.setEnabled(true, directory: folder)
        try PeopleStore.label(folder, group: 1, name: "Петя", status: "named")
        try PeopleStore.label(folder, group: 2, name: nil, status: "ignored")
        let q = try #require(PeopleQuery.parse("Петя танцует", directory: folder))
        #expect(q.ids == [1])
        #expect(q.scene == "танцует")
        let explicit = try #require(PeopleQuery.parse("person:\"Петя\"", directory: folder))
        let searcher = try Searcher(store: store, loadVectors: false)
        #expect(try searcher.searchPeople(explicit, queryVector: nil, kinds: nil, limit: 20).map(\.path) == ["/test/a.jpg"])
        #expect(try PeopleStore.snapshot(folder).groups.count == 2)
        try PeopleStore.move(folder, from: 2, faces: [2], to: 1)
        #expect(try PeopleStore.faces(folder, group: 1).count == 2)
        #expect(try PeopleStore.faces(folder, group: 1).allSatisfy(\.manual))
        #expect(try searcher.searchPeople(explicit, queryVector: nil, kinds: nil, limit: 20).count == 2)
        try store.db.run("UPDATE files SET mtime=2 WHERE id=2")
        #expect(try searcher.searchPeople(explicit, queryVector: nil, kinds: nil, limit: 20).count == 1)
        try PeopleStore.setEnabled(false, directory: folder)
        #expect(PeopleQuery.parse("Петя", directory: folder) == nil)
    }
}
