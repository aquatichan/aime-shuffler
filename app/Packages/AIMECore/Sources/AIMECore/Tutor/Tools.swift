import Foundation

/// Tools the tutor can call. Schemas are strict: additionalProperties false and
/// every property required (nullable where optional).
public enum TutorTools {
    public static let boardDraw = "board_draw"
    public static let boardErase = "board_erase"
    public static let boardClear = "board_clear"
    public static let boardFrame = "board_frame"
    public static let boardFocus = "board_focus"
    public static let searchBank = "search_bank"
    public static let getSolution = "get_solution"

    static func obj(_ props: [String: JSONValue]) -> JSONValue {
        ["type": "object", "properties": .object(props), "required": .array(props.keys.sorted().map { .string($0) }), "additionalProperties": false]
    }

    static let numberOrNull: JSONValue = ["type": .array(["number", "null"])]
    static let stringOrNull: JSONValue = ["type": .array(["string", "null"])]

    static let opSchema: JSONValue = obj([
        "id": ["type": "string", "description": "Stable id; reuse it to replace an item"],
        "kind": ["type": "string", "enum": .array(OpKind.allCases.map { .string($0.rawValue) })],
        "coords": ["type": "string", "enum": .array(CoordSpace.allCases.map { .string($0.rawValue) }),
                   "description": "asy = the figure's Asymptote coordinates (only when asy source was given); image01 = fractions of the figure image, origin top-left; board = free space"],
        "points": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                   "description": "[[x,y],...]. segment/line/ray/arrow: 2 points; angle_mark/right_angle/arc: [A, vertex, B]; circle/label/text_box: 1 point"],
        "radius": numberOrNull,
        "text": stringOrNull,
        "style": obj([
            "color": ["type": "string", "enum": .array(BoardColor.allCases.map { .string($0.rawValue) })],
            "width": ["type": "number"],
            "dashed": ["type": "boolean"],
            "fill": ["type": "boolean"],
        ]),
    ])

    static let rectSchema: JSONValue = obj([
        "x": ["type": "number"], "y": ["type": "number"], "width": ["type": "number"], "height": ["type": "number"],
    ])

    public static func board() -> [ToolSpec] {
        [
            ToolSpec(name: boardDraw,
                     description: "Draw on the student's whiteboard on top of the problem figure. Use it to mark angles, equal lengths, auxiliary lines and key points, or to sketch a new diagram in free space.",
                     inputSchema: obj(["ops": ["type": "array", "items": opSchema]])),
            ToolSpec(name: boardErase, description: "Remove items you drew earlier, by id.",
                     inputSchema: obj(["ids": ["type": "array", "items": ["type": "string"]]])),
            ToolSpec(name: boardClear, description: "Remove everything you have drawn. The student's own ink is kept.",
                     inputSchema: obj([:])),
            ToolSpec(name: boardFrame,
                     description: "Save a named camera view (board coordinates) so the student can step through your explanation, e.g. 'Step 2: similar triangles'.",
                     inputSchema: obj(["name": ["type": "string"], "rect": rectSchema])),
            ToolSpec(name: boardFocus, description: "Move the student's view to a saved frame.",
                     inputSchema: obj(["name": ["type": "string"]])),
        ]
    }

    public static func bank() -> [ToolSpec] {
        [
            ToolSpec(name: searchBank,
                     description: "Full-text search of the local problem bank. Returns ids, titles and the first line of each statement.",
                     inputSchema: obj([
                        "query": ["type": "string"],
                        "band": ["type": .array(["string", "null"]), "enum": ["A1", "A2", "A3", nil]],
                        "limit": ["type": "integer"],
                     ])),
            ToolSpec(name: getSolution, description: "Read one of the published solutions of a problem in the bank.",
                     inputSchema: obj(["problem_id": ["type": "string"], "index": ["type": "integer"]])),
        ]
    }

    public static func all() -> [ToolSpec] { board() + bank() }

    // MARK: decoding (validate before running: eager streaming skips server-side validation)

    public struct DrawInput: Decodable { public var ops: [DrawOp] }
    public struct EraseInput: Decodable { public var ids: [String] }
    public struct FrameInput: Decodable { public var name: String; public var rect: BRect }
    public struct FocusInput: Decodable { public var name: String }
    public struct SearchInput: Decodable { public var query: String; public var band: Band?; public var limit: Int }
    public struct SolutionInput: Decodable {
        public var problemID: String; public var index: Int
        enum CodingKeys: String, CodingKey { case problemID = "problem_id", index }
    }

    /// Runs a board tool call against `state`. Returns (content, isError) for the tool_result.
    /// Bank tools are handled by the app (they need the database).
    public static func runBoardTool(_ call: ToolCall, on state: inout BoardState) -> (String, Bool)? {
        guard [boardDraw, boardErase, boardClear, boardFrame, boardFocus].contains(call.name) else { return nil }
        guard let input = call.input else {
            return ("Your tool input was not valid JSON: \(call.rawInput.prefix(300)). Please resend it.", true)
        }
        do {
            switch call.name {
            case boardDraw: return (try state.draw(try input.decode(DrawInput.self).ops), false)
            case boardErase: return (state.erase(try input.decode(EraseInput.self).ids), false)
            case boardClear: return (state.clear(), false)
            case boardFrame:
                let f = try input.decode(FrameInput.self)
                guard f.rect.width > 0, f.rect.height > 0 else { throw BoardError.badInput("rect must have positive size") }
                return (state.addFrame(BoardFrame(name: f.name, rect: f.rect)), false)
            case boardFocus: return (try state.focus(try input.decode(FocusInput.self).name), false)
            default: return nil
            }
        } catch let e as BoardError {
            return (e.description, true)
        } catch {
            return ("Input did not match the schema: \(error)", true)
        }
    }
}
