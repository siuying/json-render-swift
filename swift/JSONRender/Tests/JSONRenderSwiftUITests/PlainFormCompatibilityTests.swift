import Foundation
import Testing
import JSONRenderSwiftUI

/// Plain forms behave exactly as before repeats existed: seven scripted scenarios
/// (``PlainFormProbes``, public API only) produce traces equal to the ones recorded from the
/// `fdc07f2` build. Change, blur and submit validation, a throwing submit with `onError`, a scoped
/// reset, hidden fields, a same-root streamed update with local edits, a spec with the same
/// document assigned again, watchers, confirmations with follow-ups, state observation, fields
/// kept across a new root, a submit inside a `Form` with a required field beside it, a
/// watcher's 20-step async workflow, a submit with a `scope` param, host actions named like the
/// screen catalog's navigation actions, and custom elements named `Tab` and `Sheet`.
@Suite("Plain form compatibility")
@MainActor
struct PlainFormCompatibilityTests {
    @Test func validationMatchesTheBaseline() async throws {
        let trace = try await PlainFormProbes.validationTrace()
        #expect(trace.count == Self.validation.count)
        for (index, (line, expected)) in zip(trace, Self.validation).enumerated() {
            #expect(line == expected, "step \(index)")
        }
    }

    @Test func actionsMatchTheBaseline() async throws {
        let trace = try await PlainFormProbes.actionTrace()
        #expect(trace.count == Self.action.count)
        for (index, (line, expected)) in zip(trace, Self.action).enumerated() {
            #expect(line == expected, "step \(index)")
        }
    }

    /// A submit inside a `Form` validates the required field beside the `Form` too: a `Form` is
    /// no validation boundary.
    @Test func aFormBesideFieldsMatchesTheBaseline() async throws {
        let trace = try await PlainFormProbes.formBesideFieldsTrace()
        #expect(trace.count == Self.formBesideFields.count)
        for (index, (line, expected)) in zip(trace, Self.formBesideFields).enumerated() {
            #expect(line == expected, "step \(index)")
        }
    }

    /// A watcher whose async host handler advances a counter one step per run runs all 20 steps
    /// (within the cascade's run limit).
    @Test func anAsyncWatcherWorkflowMatchesTheBaseline() async throws {
        let trace = try await PlainFormProbes.asyncWatcherTrace()
        #expect(trace.count == Self.asyncWatcher.count)
        for (index, (line, expected)) in zip(trace, Self.asyncWatcher).enumerated() {
            #expect(line == expected, "step \(index)")
        }
    }

    /// A host passing `scope` to `submit` as an ordinary param: every visible field is validated,
    /// and the handler gets the params unchanged.
    @Test func aLegacySubmitScopeMatchesTheBaseline() async throws {
        let trace = try await PlainFormProbes.legacySubmitScopeTrace()
        #expect(trace.count == Self.legacySubmitScope.count)
        for (index, (line, expected)) in zip(trace, Self.legacySubmitScope).enumerated() {
            #expect(line == expected, "step \(index)")
        }
    }

    /// Host actions named like the screen catalog's navigation actions are ordinary host actions:
    /// handled ones get their params exactly, unhandled ones are ignored.
    @Test func hostActionsNamedLikeNavigationMatchTheBaseline() async throws {
        let trace = try await PlainFormProbes.navigationNamedHostActionsTrace()
        #expect(trace.count == Self.navigationNamedHostActions.count)
        for (index, (line, expected)) in zip(trace, Self.navigationNamedHostActions).enumerated() {
            #expect(line == expected, "step \(index)")
        }
    }

    /// Custom components named `Tab` and `Sheet` are ordinary elements in a plain form: a `Tab`
    /// outside the render plan dispatches its events; a `Sheet` nothing presents has its fields
    /// validated, its watchers fired and its buttons dispatched.
    @Test func elementsNamedLikeNavigationMatchTheBaseline() async throws {
        let trace = try await PlainFormProbes.navigationNamedElementsTrace()
        #expect(trace.count == Self.navigationNamedElements.count)
        for (index, (line, expected)) in zip(trace, Self.navigationNamedElements).enumerated() {
            #expect(line == expected, "step \(index)")
        }
    }

    /// A custom element named `NavigationStack` is an ordinary container in a plain form, not a
    /// path that expands like a `repeat`: with no `repeat` anywhere, a same-root streamed update
    /// merges state as at `fdc07f2` and keeps a local edit inside an array, however many child
    /// references the custom stack lists (more than the repeat-declaration walk visits).
    @Test func aCustomNavigationStackKeepsLocalEditsAcrossAStream() {
        func spec(version: Int) -> Spec {
            Spec(json: [
                "root": "root",
                "elements": [
                    "root": ["type": "VStack", "children": ["stack"]],
                    "stack": ["type": "NavigationStack", "children": .array(Array(repeating: "title", count: 200_001))],
                    "title": ["type": "TextField", "props": ["label": "Title", "value": ["$bindState": "/drafts/0/title"]]],
                ],
                "state": ["version": .number(Double(version)), "drafts": [["title": "seed"]]],
            ])
        }
        let session = FormSession(spec: spec(version: 1))
        session.store.set("edited", at: "/drafts/0/title")
        session.spec = spec(version: 2)
        #expect(session.store.peek(at: "/version") == 2)
        #expect(session.store.peek(at: "/drafts/0/title") == "edited")
    }

    /// Recorded from `fdc07f2`.
    static let navigationNamedElements: [String] = [
        #"initial: /form/name=[]|t=false|v=false /form/note=[]|t=false|v=false state={form:{name:"Ann",note:""},open:false} fields=["name", "note"] calls=[]"#,
        #"tab pressed: /form/name=[]|t=false|v=false /form/note=[]|t=false|v=false state={form:{name:"Ann",note:""},open:false,tabbed:true} fields=["name", "note"] calls=["tabPressed {name:\"Ann\"}"]"#,
        #"save pressed: /form/name=[]|t=false|v=false /form/note=[]|t=false|v=false state={form:{name:"Ann",note:""},open:false,savedFrom:"sheet",tabbed:true} fields=["name", "note"] calls=["tabPressed {name:\"Ann\"}", "saved {note:\"\"}"]"#,
        #"sheet pressed: /form/name=[]|t=false|v=false /form/note=[]|t=false|v=false state={form:{name:"Ann",note:""},open:false,savedFrom:"sheet",tabbed:true} fields=["name", "note"] calls=["tabPressed {name:\"Ann\"}", "saved {note:\"\"}", "sheetPressed {open:false}"]"#,
        #"note typed: /form/name=[]|t=false|v=false /form/note=[]|t=true|v=true state={form:{name:"Ann",note:"hi"},log:{note:"hi"},open:false,savedFrom:"sheet",tabbed:true} fields=["name", "note"] calls=["tabPressed {name:\"Ann\"}", "saved {note:\"\"}", "sheetPressed {open:false}"]"#,
        #"note cleared: /form/name=[]|t=false|v=false /form/note=["Note required"]|t=true|v=true state={form:{name:"Ann",note:""},log:{note:""},open:false,savedFrom:"sheet",tabbed:true} fields=["name", "note"] calls=["tabPressed {name:\"Ann\"}", "saved {note:\"\"}", "sheetPressed {open:false}"]"#,
        #"submit: /form/name=[]|t=true|v=true /form/note=["Note required"]|t=true|v=true state={form:{name:"Ann",note:""},log:{note:""},open:false,savedFrom:"sheet",tabbed:true} fields=["name", "note"] calls=["tabPressed {name:\"Ann\"}", "saved {note:\"\"}", "sheetPressed {open:false}"]"#,
        #"submit valid: /form/name=[]|t=true|v=true /form/note=[]|t=true|v=true state={form:{name:"Ann",note:"done"},log:{note:"done"},open:false,savedFrom:"sheet",tabbed:true} fields=["name", "note"] calls=["tabPressed {name:\"Ann\"}", "saved {note:\"\"}", "sheetPressed {open:false}", "submit {data:{name:\"Ann\",note:\"done\"}}"]"#,
        #"validateAll true"#,
    ]

    /// Recorded from `fdc07f2`.
    static let legacySubmitScope: [String] = [
        #"both empty: /form/outside=["Outside required"]|t=true|v=true /form/inside=["Inside required"]|t=true|v=true /form/hidden=[]|t=false|v=false state={form:{hidden:"",inside:"",outside:""}} received=[]"#,
        #"inside filled: /form/outside=["Outside required"]|t=true|v=true /form/inside=[]|t=true|v=true /form/hidden=[]|t=false|v=false state={form:{hidden:"",inside:"in",outside:""}} received=[]"#,
        #"host scoped submit: /form/outside=["Outside required"]|t=true|v=true /form/inside=[]|t=true|v=true /form/hidden=[]|t=false|v=false state={form:{hidden:"",inside:"in",outside:""}} received=[]"#,
        #"both filled: /form/outside=[]|t=true|v=true /form/inside=[]|t=true|v=true /form/hidden=[]|t=false|v=false state={form:{hidden:"",inside:"in",outside:"out"},status:"sent"} received=["{$target:\"spec\",data:{hidden:\"\",inside:\"in\",outside:\"out\"},scope:\"form\"}"]"#,
        #"host submit: /form/outside=[]|t=true|v=true /form/inside=[]|t=true|v=true /form/hidden=[]|t=false|v=false state={form:{hidden:"",inside:"in",outside:"out"},status:"sent"} received=["{$target:\"spec\",data:{hidden:\"\",inside:\"in\",outside:\"out\"},scope:\"form\"}", "{data:1,scope:\"nowhere\"}"]"#,
    ]

    /// Recorded from `fdc07f2`.
    static let navigationNamedHostActions: [String] = [
        #"handled: /form/name=[]|t=false|v=false /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={after:true,error:"vetoed",form:{name:"Ann"}} calls=["push {$target:\"spec\",id:7,params:{name:\"Ann\"},route:\"detail\",stack:\"main\"}", "pop {count:2,stack:\"Ann\"}", "selectTab {tab:\"settings\",tabView:\"tabs\"}", "dismiss {sheet:\"editor\"}"] running=[]"#,
        #"unhandled: /form/name=[]|t=false|v=false /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={after:true,bare:true,error:"vetoed",form:{name:"Ann"}} calls=[] running=[]"#,
        #"host perform: /form/name=[]|t=false|v=false /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={after:true,bare:true,error:"vetoed",form:{name:"Ann"}} calls=["push {$target:\"host\",route:\"x\"}"] running=[]"#,
        #"validateAll true"#,
    ]

    /// Recorded from `fdc07f2`.
    static let asyncWatcher: [String] = [
        #"initial: state={counter:0} runs=[] observed=[] running=[]"#,
        #"settled: state={counter:20} runs=["1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15", "16", "17", "18", "19", "20"] observed=["1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15", "16", "17", "18", "19", "20"] running=[]"#,
    ]

    /// Recorded from `fdc07f2`.
    static let formBesideFields: [String] = [
        #"both empty: /form/outside=["Outside required"]|t=true|v=true /form/inside=["Inside required"]|t=true|v=true state={form:{inside:"",outside:""}} submitted=[]"#,
        #"inside filled: /form/outside=["Outside required"]|t=true|v=true /form/inside=[]|t=true|v=true state={form:{inside:"in",outside:""}} submitted=[]"#,
        #"host submit: /form/outside=["Outside required"]|t=true|v=true /form/inside=[]|t=true|v=true state={form:{inside:"in",outside:""}} submitted=[]"#,
        #"both filled: /form/outside=[]|t=true|v=true /form/inside=[]|t=true|v=true state={form:{inside:"in",outside:"out"},status:"sent"} submitted=["{inside:\"in\",outside:\"out\"}"]"#,
    ]

    /// Recorded from `fdc07f2`.
    static let validation: [String] = [
        #"initial: /form/name=[]|t=false|v=false /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"name a: /form/name=[]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"",name:"a",needsPhone:false,nick:"",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"name cleared: /form/name=["Name required"]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"email typed: /form/name=["Name required"]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"bad",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"email blurred: /form/name=["Name required"]|t=true|v=true /form/email=["Bad email"]|t=true|v=true /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"bad",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"submit invalid: /form/name=["Name required"]|t=true|v=true /form/email=["Bad email"]|t=true|v=true /form/age=["Age numeric"]|t=true|v=true /form/nick=["Nick required"]|t=true|v=true /form/phone=[]|t=true|v=true state={form:{age:"",email:"bad",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"submitted []"#,
        #"fixed some: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=["Age numeric"]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={form:{age:"x",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"n",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"age 13: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={form:{age:"13",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"n",phone:"",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
        #"submit throws: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={form:{age:"13",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"n",phone:"",showNick:true},status:"too young"} fields=["name", "email", "age", "nick", "phone"]"#,
        #"submit ok: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"n",phone:"",showNick:true},status:"sent"} fields=["name", "email", "age", "nick", "phone"]"#,
        #"submitted ["{age:\"13\",email:\"ann@example.com\",name:\"Ann\",needsPhone:false,nick:\"n\",phone:\"\",showNick:true}", "{age:\"30\",email:\"ann@example.com\",name:\"Ann\",needsPhone:false,nick:\"n\",phone:\"\",showNick:true}"]"#,
        #"needs phone: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=["Phone required"]|t=true|v=true state={form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:true,nick:"n",phone:"",showNick:true},status:"sent"} fields=["name", "email", "age", "nick", "phone"]"#,
        #"scoped reset: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=["Phone required"]|t=true|v=true state={form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"n",phone:"",showNick:true},status:"sent"} fields=["name", "email", "age", "nick", "phone"]"#,
        #"equal spec after scoped reset: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=["Phone required"]|t=true|v=true state={form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"n",phone:"",showNick:true},status:"sent"} fields=["name", "email", "age", "nick", "phone"]"#,
        #"nick hidden: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"",phone:"",showNick:false},status:"sent"} fields=["name", "email", "age", "phone"]"#,
        #"validateAll true"#,
        #"after validateAll: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"",phone:"",showNick:false},status:"sent"} fields=["name", "email", "age", "phone"]"#,
        #"streamed: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={extra:1,form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"",phone:"seeded",showNick:false},status:"sent"} fields=["name", "email", "age", "phone"]"#,
        #"equal spec: /form/name=[]|t=true|v=true /form/email=[]|t=true|v=true /form/age=[]|t=true|v=true /form/nick=[]|t=true|v=true /form/phone=[]|t=true|v=true state={extra:1,form:{age:"30",email:"ann@example.com",name:"Ann",needsPhone:false,nick:"",phone:"seeded",showNick:false},status:"sent"} fields=["name", "email", "age", "phone"]"#,
        #"full reset: /form/name=[]|t=false|v=false /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={extra:1,form:{age:"",email:"",name:"Zed",needsPhone:false,nick:"",phone:"seeded",showNick:true}} fields=["name", "email", "age", "nick", "phone"]"#,
    ]

    /// Recorded from `fdc07f2`.
    static let action: [String] = [
        #"watched: /form/name=[]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"",name:"Bo",needsPhone:false,nick:"",phone:"",showNick:true},log:{name:"Bo"}} notes=1 observed=["/form/name", "/log/name"]"#,
        #"same value: /form/name=[]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"",name:"Bo",needsPhone:false,nick:"",phone:"",showNick:true},log:{name:"Bo"}} notes=1 observed=["/form/name", "/log/name"]"#,
        #"confirmation Sure? / Really Bo"#,
        #"confirmed: /form/name=[]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={confirmed:"Bo",form:{age:"",email:"",name:"Bo",needsPhone:false,nick:"",phone:"",showNick:true},log:{name:"Bo"}} notes=2 observed=["/form/name", "/log/name", "/confirmed"]"#,
        #"cancelled: /form/name=[]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={confirmed:"Bo",form:{age:"",email:"",name:"Cy",needsPhone:false,nick:"",phone:"",showNick:true},log:{name:"Cy"}} notes=3 observed=["/form/name", "/log/name", "/confirmed", "/form/name", "/log/name"]"#,
        #"perform: /form/name=[]|t=true|v=true /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={confirmed:"Bo",form:{age:"42",email:"",name:"Cy",needsPhone:false,nick:"",phone:"",showNick:true},log:{name:"Cy"}} notes=3 observed=["/form/name", "/log/name", "/confirmed", "/form/name", "/log/name", "/form/age"]"#,
        #"new root: /form/name=[]|t=false|v=false /form/email=[]|t=false|v=false /form/age=[]|t=false|v=false /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} notes=3 observed=["/form/name", "/log/name", "/confirmed", "/form/name", "/log/name", "/form/age", ""]"#,
        #"retained name valid=false"#,
        #"retained age valid=false"#,
        #"retained used: /form/name=["Name required"]|t=true|v=true /form/email=[]|t=false|v=false /form/age=["Age numeric"]|t=true|v=true /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"",email:"",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} notes=3 observed=["/form/name", "/log/name", "/confirmed", "/form/name", "/log/name", "/form/age", ""]"#,
        #"after retained: /form/name=["Name required"]|t=true|v=true /form/email=[]|t=false|v=false /form/age=["Age numeric"]|t=true|v=true /form/nick=[]|t=false|v=false /form/phone=[]|t=false|v=false state={form:{age:"x",email:"",name:"",needsPhone:false,nick:"",phone:"",showNick:true}} notes=3 observed=["/form/name", "/log/name", "/confirmed", "/form/name", "/log/name", "/form/age", "", "/form/age"]"#,
    ]
}
