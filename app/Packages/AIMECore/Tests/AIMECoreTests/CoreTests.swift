import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AIMECore

func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

func runAnthropic(_ name: String) throws -> (events: [LLMEvent], turn: LLMTurn) {
    var acc = Anthropic.StreamAccumulator()
    var events: [LLMEvent] = []
    for e in SSEParser.parseAll(try fixture(name)) { events += acc.consume(e) }
    guard case .finished(let turn)? = events.last else { throw BoardError.badInput("no finish") }
    return (events, turn)
}

// MARK: answers

@Suite struct AnswerTests {
    let aime = Problem(id: "aime-2019-I-01", source: "aops", contest: "AIME", year: 2019, season: "I", number: 1,
                       statement: "", answer: "070", answerFormat: .integer0to999)

    @Test func aimeLeadingZeros() {
        #expect(AnswerChecker.check("70", against: aime) == .correct)
        #expect(AnswerChecker.check("070", against: aime) == .correct)
        #expect(AnswerChecker.check("71", against: aime) == .incorrect)
        #expect(AnswerChecker.check(" ", against: aime) == .incorrect)
    }

    @Test func alternativeAnswers() {
        let p = Problem(id: "aime-2022-II-08", source: "hf", contest: "AIME", year: 2022, season: "II", number: 8,
                        statement: "", answer: "080 or 081", answerFormat: .integer0to999)
        #expect(AnswerChecker.check("80", against: p) == .correct)
        #expect(AnswerChecker.check("081", against: p) == .correct)
        #expect(AnswerChecker.check("82", against: p) == .incorrect)
    }

    @Test func latexEquivalents() {
        #expect(AnswerChecker.compare("\\frac{3}{6}", "1/2") == .correct)
        #expect(AnswerChecker.compare("\\dfrac{1}{2}", "0.5") == .correct)
        #expect(AnswerChecker.compare("2\\sqrt{3}", "\\sqrt{12}") == .correct)
        #expect(AnswerChecker.compare("\\sqrt[3]{8}", "2") == .correct)
        #expect(AnswerChecker.compare("3\\pi", "9.42477796076938") == .correct)
        #expect(AnswerChecker.compare("2^{10}", "1024") == .correct)
        #expect(AnswerChecker.compare("\\frac{\\sqrt{2}}{2}", "\\frac{1}{\\sqrt{2}}") == .correct)
        #expect(AnswerChecker.compare("5", "6") == .incorrect)
        #expect(AnswerChecker.compare("x+1", "1+x") == .undetermined)
    }

    @Test func multipleChoice() {
        let amc = Problem(id: "amc12-2022-A-23", source: "aops", contest: "AMC 12", year: 2022, season: "A", number: 23,
                          statement: "", answer: "B", answerFormat: .choice,
                          choices: ["A": "4", "B": "\\frac{5}{2}", "C": "6", "D": "7", "E": "8"])
        #expect(AnswerChecker.check("b", against: amc) == .correct)
        #expect(AnswerChecker.check("(C)", against: amc) == .incorrect)
        #expect(AnswerChecker.check("2.5", against: amc) == .correct)
    }
}

// MARK: filter

@Suite struct FilterTests {
    @Test func defaultFilterHidesReviewItems() {
        let sql = ProblemFilter().sql()
        #expect(sql.whereClause.contains("needs_review"))
        #expect(sql.arguments.isEmpty)
    }

    @Test func combinedFilter() {
        var f = ProblemFilter()
        f.sources = ["hmmt", "aops"]
        f.bands = [.a3]
        f.yearRange = 2010...2020
        f.includeAHSME = false
        f.includeNeedsReview = true
        let sql = f.sql(excluding: ["x"], restrictTo: ["a", "b"])
        #expect(sql.whereClause == "source IN (?,?) AND band IN (?) AND year BETWEEN ? AND ? AND contest <> 'AHSME' AND id NOT IN (?) AND id IN (?,?)")
        #expect(sql.arguments == [.text("aops"), .text("hmmt"), .text("A3"), .int(2010), .int(2020), .text("x"), .text("a"), .text("b")])
    }

    @Test func emptyRestrictionMatchesNothing() {
        #expect(ProblemFilter().sql(restrictTo: []).whereClause.hasSuffix("AND 0"))
    }

    @Test func weightedPick() {
        var rng = SystemRandomNumberGenerator()
        let id = WeightedPicker().pick([("a", 0), ("b", 5)], using: &rng)
        #expect(id == "b")
        #expect(WeightedPicker.weight(reviewDue: true, topicAccuracy: 0) == 6)
    }
}

// MARK: review

@Suite struct ReviewTests {
    @Test func intervalsGrow() {
        let t0 = Date(timeIntervalSince1970: 0)
        var s = ReviewScheduler.next(nil, grade: .good, now: t0)
        #expect(s.intervalDays == 4)
        s = ReviewScheduler.next(s, grade: .good, now: t0)
        #expect(s.intervalDays == 10)
        s = ReviewScheduler.next(s, grade: .again, now: t0)
        #expect(s.intervalDays == 1 && s.repetitions == 0)
        #expect(ReviewScheduler.grade(correct: true, usedHints: false, seconds: 60, band: .a2) == .easy)
        #expect(ReviewScheduler.grade(correct: false, usedHints: false, seconds: 60, band: .a2) == .again)
    }
}

// MARK: streaming

@Suite struct StreamTests {
    @Test func sseParser() {
        let ev = SSEParser.parseAll("event: a\ndata: 1\ndata: 2\n\n: comment\ndata: x\n")
        #expect(ev == [.init(event: "a", data: "1\n2"), .init(event: nil, data: "x")])
    }

    @Test func parserWithoutBlankLines() throws {
        // Same fixture with blank lines removed, as URLSession's .lines delivers it.
        var p = SSEParser()
        var acc = Anthropic.StreamAccumulator()
        var events: [LLMEvent] = []
        for line in try fixture("anthropic_tool_use.sse").components(separatedBy: "\n") where !line.isEmpty {
            if let e = p.feedSkippingBlanks(line) { events += acc.consume(e) }
        }
        guard case .finished(let turn)? = events.last else { Issue.record("no finish"); return }
        #expect(turn.toolCalls.count == 1 && turn.text.hasPrefix("Look at angle"))
    }

    @Test func anthropicToolUseTurn() throws {
        let (events, turn) = try runAnthropic("anthropic_tool_use.sse")
        #expect(events.first == .started(model: "claude-opus-5-5"))
        #expect(events.contains(.thinkingDelta("The student needs the angle at B.")))
        #expect(turn.text == "Look at angle $ABC$ — I marked it.")
        #expect(turn.stopReason == .toolUse)
        #expect(turn.toolCalls.count == 1)
        let content = try #require(turn.historyMessage["content"]?.arrayValue)
        #expect(content.count == 3)
        #expect(content[0]["signature"]?.stringValue == "sigABC")  // thinking round-trips
        #expect(content[2]["_raw_input"] == nil)

        var board = BoardState.withFigure(pixelSize: BPoint(800, 400))
        let (msg, isError) = try #require(TutorTools.runBoardTool(turn.toolCalls[0], on: &board))
        #expect(!isError, "\(msg)")
        #expect(board.items.first?.points[1] == BPoint(300, 150))
    }

    @Test func refusalBlocksTools() throws {
        let (_, turn) = try runAnthropic("anthropic_refusal_truncated_tool.sse")
        #expect(turn.stopReason == .refusal(category: "cyber", explanation: "test"))
        #expect(!turn.stopReason.allowsToolExecution)
        #expect(turn.toolCalls.first?.input == nil)  // truncated JSON is not trusted
    }

    @Test func fallbackEchoRule() throws {
        let (events, turn) = try runAnthropic("anthropic_fallback.sse")
        #expect(events.contains(.fallback(from: "claude-opus-5-5", to: "claude-opus-5")))
        let types = try #require(turn.historyMessage["content"]?.arrayValue).map { $0["type"]?.stringValue }
        #expect(types == ["text", "fallback", "text"])  // thinking before the boundary is dropped
        #expect(turn.text == "Partial answer.")
    }

    @Test func openAIToolCall() throws {
        var acc = OpenAICompatible.StreamAccumulator()
        var events: [LLMEvent] = []
        for e in SSEParser.parseAll(try fixture("openai_tool_call.sse")) { events += acc.consume(e) }
        guard case .finished(let turn)? = events.last else { Issue.record("no finish"); return }
        #expect(events.contains(.thinkingDelta("thinking...")))
        #expect(turn.text == "Here is a hint.")
        #expect(turn.toolCalls == [ToolCall(id: "call_a", name: "board_focus", input: ["name": "Step 1"], rawInput: "{\"name\": \"Step 1\"}")])
        #expect(turn.historyMessage["tool_calls"]?.arrayValue?.count == 1)
    }

    @Test func requestBodyShape() throws {
        let body = Anthropic.requestBody(model: .opus, effort: .medium, system: Tutor.systemPrompt,
                                         problemContext: [Anthropic.text("PROBLEM")],
                                         history: [Anthropic.userMessage([Anthropic.text("hi")])],
                                         tools: TutorTools.all())
        #expect(body["thinking"]?["type"] == "adaptive")
        #expect(body["fallbacks"] == "default")
        #expect(body["tool_choice"]?["type"] == "auto")
        let first = try #require(body["messages"]?.arrayValue?.first?["content"]?.arrayValue)
        #expect(first.count == 2)
        #expect(first[0]["cache_control"]?["type"] == "ephemeral")
        #expect(body["temperature"] == nil)
        let tools = try #require(body["tools"]?.arrayValue)
        #expect(tools.allSatisfy { $0["strict"] == true && $0["eager_input_streaming"] == true })
        // strict schemas: every property required
        for t in tools {
            let schema = try #require(t["input_schema"])
            let props = Set(schema["properties"]?.objectValue?.keys.map { $0 } ?? [])
            let req = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            #expect(props == req, "\(t["name"]?.stringValue ?? "")")
        }
        let req = Anthropic.urlRequest(apiKey: "k", body: body)
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    }
}

// MARK: board + router

@Suite struct BoardTests {
    @Test func asyTransform() throws {
        // asy unit = 100 px, origin at pixel (50, 350) in an 800x400 image; board figure is 600 wide.
        var b = BoardState.withFigure(pixelSize: BPoint(800, 400), asyScale: 100, asyOffset: BPoint(50, 350))
        let op = DrawOp(id: "c", kind: .circle, coords: .asy, points: [[1, 1]], radius: 1)
        _ = try b.draw([op])
        let item = try #require(b.items.first)
        #expect(item.points[0] == BPoint(112.5, 187.5))
        #expect(item.radius == 75)
    }

    @Test func validationErrors() {
        var b = BoardState()
        #expect(throws: BoardError.self) { try b.draw([DrawOp(id: "s", kind: .segment, coords: .board, points: [[0, 0]])]) }
        #expect(throws: BoardError.self) { try b.draw([DrawOp(id: "p", kind: .point, coords: .asy, points: [[0, 0]])]) }
        #expect(throws: BoardError.self) { try b.focus("nope") }
    }

    @Test func replaceAndErase() throws {
        var b = BoardState()
        _ = try b.draw([DrawOp(id: "p", kind: .point, coords: .board, points: [[0, 0]])])
        _ = try b.draw([DrawOp(id: "p", kind: .point, coords: .board, points: [[5, 5]])])
        #expect(b.items.count == 1 && b.items[0].points[0] == BPoint(5, 5))
        _ = b.erase(["p"])
        #expect(b.items.isEmpty)
    }

    @Test func router() {
        let R = ProviderRouter.self
        #expect(R.route(preference: .automatic, localReachable: true, configured: [.claude]) == .use(.local))
        #expect(R.route(preference: .automatic, localReachable: false, configured: [.claude]) == .use(.claude))
        // Automatic prefers the chosen fallback, else any configured cloud provider.
        #expect(R.route(preference: .automatic, localReachable: false, configured: [.claude, .gemini], fallback: .gemini) == .use(.gemini))
        #expect(R.route(preference: .automatic, localReachable: false, configured: [.openrouter], fallback: .claude) == .use(.openrouter))
        #expect(R.route(preference: .openai, localReachable: true, configured: [.openai]) == .use(.openai))
        for (pref, configured) in [(ProviderChoice.local, Set<AIProvider>()), (.gemini, [.claude]), (.automatic, [])] {
            if case .unavailable = R.route(preference: pref, localReachable: false, configured: configured) {} else {
                Issue.record("expected unavailable for \(pref)")
            }
        }
    }

    @Test func cloudEndpoints() throws {
        #expect(OpenAICompatible.Endpoint.cloud(.openai, apiKey: "", model: "m") == nil)
        #expect(OpenAICompatible.Endpoint.cloud(.gemini, apiKey: "k", model: "") == nil)
        let ep = try #require(OpenAICompatible.Endpoint.cloud(.openrouter, apiKey: "k", model: "vendor/model"))
        #expect(ep.chatURL.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        let req = OpenAICompatible.urlRequest(endpoint: ep, body: [:])
        #expect(req.value(forHTTPHeaderField: "authorization") == "Bearer k")
        #expect(req.value(forHTTPHeaderField: "X-Title") == "AIME Shuffler")
        let gem = try #require(OpenAICompatible.Endpoint.cloud(.gemini, apiKey: "k", model: "g"))
        #expect(gem.chatURL.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        #expect(AIProvider.claude.keyAccount == "anthropic_api_key" && AIProvider.gemini.keyAccount == "gemini_api_key")
    }

    @Test func figureImageAndModelList() {
        let ep = OpenAICompatible.Endpoint(baseURL: URL(string: "http://x/v1")!, model: "m")
        let body = OpenAICompatible.requestBody(endpoint: ep, system: "S", problemContext: "P",
                                                history: [OpenAICompatible.userMessage("hi")], tools: [], figurePNGBase64: "AAAA")
        let msgs = body["messages"]?.arrayValue ?? []
        #expect(msgs.count == 3)
        #expect(msgs[1]["content"]?.arrayValue?[1]["image_url"]?["url"] == "data:image/png;base64,AAAA")
        let openai = Data(#"{"object":"list","data":[{"id":"b-model"},{"id":"a-model"}]}"#.utf8)
        #expect(OpenAICompatible.parseModelIDs(openai) == ["a-model", "b-model"])
        let gemini = Data(#"{"data":[{"id":"models/gemini-x"}]}"#.utf8)
        #expect(OpenAICompatible.parseModelIDs(gemini) == ["gemini-x"])
        let ollama = Data(#"{"models":[{"name":"qwen3:32b"}]}"#.utf8)
        #expect(OpenAICompatible.parseModelIDs(ollama) == ["qwen3:32b"])
    }

    @Test func tutorContextHidesNothingFromModelButLabelsIt() {
        let p = Problem(id: "x", source: "aops", contest: "AIME", year: 2020, season: "I", number: 3,
                        statement: "S", answer: "042", asy: ["draw((0,0)--(1,1));"])
        let ctx = Tutor.problemContext(p, solutions: [ProblemSolution(problemID: "x", idx: 0, body: "B", author: "al")])
        #expect(ctx.contains("OFFICIAL ANSWER") && ctx.contains("042") && ctx.contains("```asy"))
        #expect(p.title == "2020 AIME I #3")
        #expect(Tutor.userTurn("hi", mode: .hint, hintLevel: .keyIdea, solutionsRevealed: false).contains("level-2"))
    }
}

@Test func difficultySourceAndPosition() {
    var p = Problem(id: "hmmt-2015-feb-geo-04", source: "hmmt", contest: "HMMT February", year: 2015, season: "feb",
                    round: "geo", number: 4, statement: "s", answer: "7", answerFormat: .integer, difficulty: 4.5,
                    band: .a2, topics: ["Geometry", "Calculus"], flags: ["difficulty_ai"])
    #expect(p.difficultySource == .aiRated)
    #expect(p.aimePosition == 8)
    #expect(p.knownTopics == [.geometry])
    p.flags = ["difficulty_prior"]
    #expect(p.difficultySource == .roundPosition)
    p.difficulty = 9
    #expect(p.aimePosition == 15)
    let s = ProblemSolution(problemID: "x", idx: 0, body: "b", author: "AI-written (m), final answer checked", sourceURL: nil)
    #expect(s.isAIWritten)
}
