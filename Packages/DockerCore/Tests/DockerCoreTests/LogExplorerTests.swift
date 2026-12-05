@testable import DockerCore
import Foundation
import Testing

private let web = LogSource(containerID: "aaa111", containerName: "shop-web-1", image: "nginx:1.27", composeProject: "shop", composeService: "web")
private let db = LogSource(containerID: "bbb222", containerName: "shop-db-1", image: "postgres:17", composeProject: "shop", composeService: "db")

private func record(
    _ text: String,
    source: LogSource = web,
    stream: LogStreamKind = .stdout,
    at seconds: TimeInterval = 0,
    id: Int = 0
) -> LogRecord {
    LogRecord(
        id: id,
        line: DockerLogLine(stream: stream, timestamp: Date(timeIntervalSinceReferenceDate: seconds), text: text),
        source: source
    )
}

@Suite("Log level detection")
struct LogLevelDetectionTests {
    @Test(arguments: [
        ("2026-12-05T10:00:00Z ERROR something broke", LogLevel.error),
        ("[warn] disk almost full", .warning),
        ("2026/12/05 10:00:00 [error] 29#29: *1 open() failed", .error),
        ("warning: deprecated option", .warning),
        ("2026-12-05T10:00:00.123Z error: boom", .error),
        ("I1205 10:00:00.000000    1 main.go:10] started", .info),
        ("E1205 10:00:00.000000    1 main.go:10] failed", .error),
        ("<debug> cache miss", .debug),
        ("no error occurred while saving", .unknown),
        ("GET /index.html 200", .unknown),
        ("FATAL: the database system is shutting down", .fatal),
    ])
    func detectsLevelsInText(text: String, expected: LogLevel) {
        #expect(LogLevelDetector.detect(message: text, fields: [:]) == expected)
    }

    @Test func structuredFieldsWin() {
        #expect(record(#"{"level":"WARNING","msg":"ERROR in text"}"#).level == .warning)
        #expect(record(#"{"level":50,"msg":"pino"}"#).level == .error)
        #expect(record("time=now level=debug msg=\"cache ERROR ignored\"").level == .debug)
        #expect(record(#"{"severity":"crit"}"#).level == .fatal)
    }
}

@Suite("Log field extraction")
struct LogFieldExtractionTests {
    @Test func flattensJSONObjects() {
        let fields = LogFieldExtractor.fields(in: #"{"msg":"hi","http":{"status":502,"ok":false},"tags":["a","b"],"ratio":0.5,"none":null}"#)
        #expect(fields["msg"] == "hi")
        #expect(fields["http.status"] == "502")
        #expect(fields["http.ok"] == "false")
        #expect(fields["tags"] == #"["a","b"]"#)
        #expect(fields["ratio"] == "0.5")
        #expect(fields["none"] == nil)
    }

    @Test func parsesLogfmtPairs() {
        let fields = LogFieldExtractor.fields(in: #"10:00 INFO [main] user=42 action="log in" path=/a?b=c"#)
        #expect(fields == ["user": "42", "action": "log in", "path": "/a?b=c"])
    }

    @Test func needsTwoPairsForLogfmt() {
        #expect(LogFieldExtractor.fields(in: "retrying with n=3").isEmpty)
        #expect(LogFieldExtractor.fields(in: "{not json").isEmpty)
    }

    @Test func shadowedParsedFieldsStayReachable() {
        let entry = record(#"{"level":"WARNING","message":"inner"}"#)
        #expect(entry.value(for: "level") == "warn")
        #expect(entry.value(for: "fields.level") == "WARNING")
        #expect(entry.value(for: "fields.message") == "inner")
        #expect(LogField.queryName(forParsed: "message") == "fields.message")
        #expect(LogField.queryName(forParsed: "user") == "user")
    }

    @Test func stripsEscapesButKeepsTheColoredText() {
        let entry = record("\u{1B}[31mERROR\u{1B}[0m red")
        #expect(entry.message == "ERROR red")
        #expect(entry.ansiText == "\u{1B}[31mERROR\u{1B}[0m red")
        #expect(entry.level == .error)
        #expect(record("plain").ansiText == nil)
    }
}

@Suite("Log query language")
struct LogQueryTests {
    private let records = [
        record("ERROR connection reset by peer", source: web, stream: .stderr, id: 1),
        record("GET /api/users 200 12ms", source: web, id: 2),
        record(#"{"level":"info","msg":"checkpoint","duration_ms":1500}"#, source: db, id: 3),
        record("WARN slow query took 900ms", source: db, id: 4),
        record("user=7 action=logout", source: web, id: 5),
    ]

    private func ids(_ query: String) throws -> [Int] {
        let parsed = try LogQuery.parse(query)
        return records.filter(parsed.matches).map(\.id)
    }

    @Test func emptyQueryMatchesEverything() throws {
        #expect(try ids("").count == records.count)
        #expect(try ids("   ").count == records.count)
    }

    @Test func freeTextIsCaseInsensitiveAndImplicitlyAnded() throws {
        #expect(try ids("connection") == [1])
        #expect(try ids("CONNECTION peer") == [1])
        #expect(try ids("\"reset by\"") == [1])
        #expect(try ids("\"by reset\"") == [])
    }

    @Test func fieldsBooleansAndNegation() throws {
        #expect(try ids("container:shop-db-1") == [3, 4])
        #expect(try ids("service:web AND stream:stderr") == [1])
        #expect(try ids("level:error OR level:warn") == [1, 4])
        #expect(try ids("level:(error OR warn)") == [1, 4])
        #expect(try ids("NOT container:shop-web-1") == [3, 4])
        #expect(try ids("-container:shop-web-1 -slow") == [3])
        #expect(try ids("(connection OR checkpoint) AND project:shop") == [1, 3])
    }

    @Test func wildcardsRegexAndExists() throws {
        #expect(try ids("container:*db*") == [3, 4])
        #expect(try ids("conn*reset") == [1])
        #expect(try ids("/\\d+ms$/") == [2, 4])
        #expect(try ids("user:*") == [5])
        #expect(try ids("/api/users") == [2])
    }

    @Test func rangesCompareSeverityAndNumbers() throws {
        #expect(try ids("level >= warn") == [1, 4])
        #expect(try ids("level<info") == [])
        #expect(try ids("duration_ms > 1000") == [3])
        #expect(try ids("duration_ms <= 1000") == [])
    }

    @Test func messageFieldSearchesInsideTheLine() throws {
        #expect(try ids("message:slow") == [4])
    }

    @Test func lowercaseKeywordsAreText() throws {
        #expect(try ids("reset by") == [1])
        #expect(try ids("not") == [])
    }

    @Test func highlightTermsSkipNegatedAndFieldTerms() throws {
        let query = try LogQuery.parse("timeout \"reset by\" -noise level:error message:peer")
        #expect(query.highlightTerms == ["timeout", "reset by", "peer"])
    }

    @Test(arguments: [
        ("\"unterminated", "Unterminated quote"),
        ("(error OR warn", "Missing )"),
        ("error)", "Unbalanced )"),
        ("level:", "Expected a value for level"),
        ("/[/", "Invalid regular expression"),
        ("status >", "Expected a value after >"),
    ])
    func reportsSyntaxErrors(query: String, message: String) {
        #expect(throws: LogQueryError.self) { try LogQuery.parse(query) }
        do {
            _ = try LogQuery.parse(query)
        } catch {
            #expect(error.message == message)
        }
    }
}

@Suite("Log analytics")
struct LogAnalyticsTests {
    @Test func bufferAppendsMergesAndDropsTheOldest() {
        var buffer = LogRecordBuffer(capacity: 4)
        #expect(buffer.insert([record("b", at: 2, id: 1), record("a", at: 1, id: 0)]).change == .appended(count: 2))
        #expect(buffer.insert([record("d", at: 4, id: 2)]).change == .appended(count: 1))
        let result = buffer.insert([record("c", at: 3, id: 3), record("e", at: 5, id: 4)])
        #expect(result.change == .merged)
        #expect(result.dropped == 1)
        #expect(buffer.records.map(\.message) == ["b", "c", "d", "e"])
        #expect(buffer.droppedCount == 1)
    }

    @Test func equalTimestampsKeepArrivalOrder() {
        var buffer = LogRecordBuffer(capacity: 10)
        buffer.insert([record("second", at: 1, id: 2), record("first", at: 1, id: 1)])
        #expect(buffer.records.map(\.message) == ["first", "second"])
    }

    @Test func histogramBucketsByAlignedIntervalAndLevel() {
        let records = [
            record("ERROR a", at: 1), record("INFO b", at: 2), record("c", at: 65), record("WARN d", at: 119),
            record("out of range", at: 500),
        ]
        let domain = Date(timeIntervalSinceReferenceDate: 0)...Date(timeIntervalSinceReferenceDate: 120)
        let histogram = LogHistogram.make(records: records, domain: domain, targetBucketCount: 2)
        #expect(histogram.interval == 60)
        #expect(histogram.buckets.count == 3)
        #expect(histogram.buckets[0].count(.error) == 1)
        #expect(histogram.buckets[0].count(.info) == 1)
        #expect(histogram.buckets[1].count(.unknown) == 1)
        #expect(histogram.buckets[1].count(.warning) == 1)
        #expect(histogram.buckets.map(\.total).reduce(0, +) == 4)
        #expect(histogram.maximumTotal == 2)
    }

    @Test(arguments: [(TimeInterval(900), 60, TimeInterval(15)), (3_600, 60, 60), (86_400, 60, 1_800), (30, 60, 0.5)])
    func niceIntervals(span: TimeInterval, target: Int, expected: TimeInterval) {
        #expect(LogHistogram.niceInterval(for: span, targetBucketCount: target) == expected)
    }

    @Test func fieldSummariesListBuiltInsFirstWithTopValues() {
        let sample = [
            record("user=1 action=login", source: web),
            record("user=1 action=logout", source: web),
            record("user=2 action=login", source: db),
        ]
        let summaries = LogFieldStatistics.summarize(sample, topCount: 1)
        #expect(Array(summaries.map(\.name).prefix(3)) == ["container", "level", "stream"])
        let user = try? #require(summaries.first { $0.name == "user" })
        #expect(user?.topValues == [.init(value: "1", count: 2)])
        #expect(user?.distinctCount == 2)
        let container = summaries.first { $0.name == "container" }
        #expect(container?.topValues.first?.value == "shop-web-1")
    }

    @Test func filtersMatchExactlyAndCanBeNegatedOrDisabled() {
        let entry = record("x", source: db)
        #expect(LogFilter(field: "service", value: "DB").matches(entry))
        #expect(!LogFilter(field: "service", value: "db", negated: true).matches(entry))
        #expect(LogFilter(field: "service", value: "web", isEnabled: false).matches(entry))
        #expect(!LogFilter(field: "missing", value: "x").matches(entry))
        #expect(LogFilter(field: "missing", value: "x", negated: true).matches(entry))
    }

    @Test func logOptionsSendTheTimeWindowInWholeSeconds() {
        let options = LogOptions(follow: false, tail: nil, since: Date(timeIntervalSince1970: 100.7), until: Date(timeIntervalSince1970: 200.2))
        let items = Dictionary(uniqueKeysWithValues: options.queryItems.map { ($0.name, $0.value ?? "") })
        #expect(items["since"] == "100")
        #expect(items["until"] == "201")
        #expect(items["tail"] == "all")
        #expect(LogOptions().queryItems.contains { $0.name == "since" } == false)
    }
}
