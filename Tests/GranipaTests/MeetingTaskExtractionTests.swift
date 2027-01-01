import Foundation
import GRDB
import Testing
@testable import Granipa

/// Invented examples of the ways the task list was wrong in real use.
@Suite struct MeetingTaskExtractionTests {
    private static func tasks(_ items: String) throws -> [ActionItem] {
        let raw = #"{"title":"T","summary":"S","enhanced_notes":"N","email_draft":"E","action_items":[\#(items)]}"#
        return try #require(try EnhancementService.parse(raw).actionItems)
    }

    @Test(arguments: [
        ("done", "Show Marta the sample fabric"),
        ("dropped", "Print the brochure in-house"),
        ("conditional", "Send the invoice for the trial order"),
        ("background", "Finish repainting the shop"),
        ("routine", "Keep the shop tidy"),
        ("repeated", "Tell you how the quote is going"),
        ("courtesy", "Talk to Leo later"),
        ("unrelated", "Ask the accountant about Leo's own company"),
        ("unclear", "Confirm the first [unclear]"),
    ])
    func onlyPendingWorkBecomesATask(status: String, text: String) throws {
        let tasks = try Self.tasks("""
            {"quote":"q","status":"\(status)","owner":"You","text":"\(text)"},
            {"quote":"I'll send it","status":"open","owner":"Marta","text":"Send you the quote"}
            """)
        #expect(tasks == [ActionItem(text: "Send you the quote", owner: "Marta")])
    }

    @Test func sharedWorkReachesBothPeopleAndDoubtfulWorkIsAsked() throws {
        let tasks = try Self.tasks("""
            {"quote":"we both call","status":"open","owner":"You","text":"Call the supplier about prices"},
            {"quote":"we both call","status":"open","owner":"Leo","text":"Call the supplier about prices"},
            {"quote":"someone has to","status":"Open","owner":null,"text":"Change the lock on the side door"}
            """)
        var meeting = Meeting.new(title: "Plan", language: "en-US")
        try meeting.mergeProposedTasks(tasks)
        var catalog = TaskCatalog()
        catalog.update(meetings: [meeting], personal: [])
        #expect(catalog.entries.map(\.owner) == [.mine, .other("Leo"), .unassigned])
        let triage = TaskFilters(scope: .triage).results(in: catalog.entries, today: TaskDay(.now))
        #expect(triage.sections.flatMap(\.rows).map(\.task.text) == ["Change the lock on the side door"])
    }

    @Test func answersWithoutStatusOrWithEmptyRowsStillWork() throws {
        #expect(try Self.tasks(#"{"quote":"let me show you","status":"done"},{"status":"open","owner":"Leo [unclear]","text":"Call"}"#)
            == [ActionItem(text: "Call", owner: "Leo")])
        #expect(try Self.tasks(#"{"status":"open","owner":"Them","text":"Call"}"#) == [ActionItem(text: "Call", owner: nil)])
        for nobody in ["", " ", "[unclear]", "—", "N/A"] {
            #expect(try Self.tasks(#"{"status":"open","owner":"\#(nobody)","text":"Call"}"#) == [ActionItem(text: "Call", owner: nil)])
        }
        #expect(try Self.tasks(#"{"text":"Send deck","owner":"Ana"}"#) == [ActionItem(text: "Send deck", owner: "Ana")])
        #expect(try Self.tasks(#"{"status":"done","text":null},{"status":"open","text":" "},{"status":"open"}"#).isEmpty)
        #expect(try EnhancementService.parse(#"{"title":"T"}"#).actionItems == nil)
    }

    @Test func newNotesDoNotTouchTheSavedList() throws {
        var meeting = Meeting.new(title: "Plan", language: "es-ES")
        try meeting.mergeProposedTasks([ActionItem(text: "Tener la tienda ordenada", owner: "Tú")])
        let saved = meeting.actionItemsJSON
        try meeting.mergeProposedTasks(try Self.tasks(
            #"{"status":"routine","owner":"Tú","text":"Tener la tienda ordenada"}"#))
        #expect(meeting.actionItemsJSON == saved)
    }

    @Test func promptGivesTheMeetingDayAndTheRules() throws {
        let day = try #require(TaskDay(iso: "2028-03-15")).date
        let prompt = EnhancementService.buildPrompt(template: nil, notes: "", transcript: "[0:01] Me: hi", date: day)
        #expect(prompt.contains("## Meeting date\nWednesday, March 15, 2028"))
        for status in ["open", "done", "dropped", "conditional", "background", "routine", "repeated", "courtesy", "unrelated", "unclear"] {
            #expect(prompt.contains("- \"\(status)\":"))
        }
        #expect(prompt.contains(#""due": "YYYY-MM-DD" or null"#))
    }

    /// Prepared on Tuesday, held on Wednesday.
    @Test func theDayOfTheMeetingIsWhenItStarted() throws {
        var meeting = Meeting.new(title: "Plan", language: "es-ES")
        meeting.createdAt = Self.anchor.adding(days: -1).date
        meeting.startedAt = Self.anchor.date
        meeting.actionItemsJSON = #"[{"text":"Enviar la muestra mañana","owner":"Tú"}]"#
        var catalog = TaskCatalog()
        catalog.update(meetings: [meeting], personal: [])
        let review = TaskReview(entries: catalog.entries, today: Self.anchor, interval: 7)
        #expect(review.items[.meeting(meeting.id, 0)]?.hint?.day.iso == "2028-03-16")

        let prompt = EnhancementService.prompt(for: meeting, segments: [], template: nil)
        #expect(prompt.contains("## Meeting date\nWednesday, March 15, 2028"))
        let day = Self.anchor.date.formatted(date: .abbreviated, time: .omitted)
        let library = MeetingAskService.buildLibraryPrompt(
            meetings: [meeting], excerptsByMeeting: [:], scopeTitle: "All meetings", question: "Why?")
        #expect(library.contains(day))
        let exported = MeetingExporter.markdown(meeting: meeting, segments: [], folder: nil)
        #expect(exported.contains(Self.anchor.date.formatted(date: .long, time: .shortened)))
    }

    /// Every list shows the meetings by when they were held.
    @MainActor @Test func listsGoByWhenTheMeetingStarted() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        func save(_ title: String, prepared: Int, held: Int?) throws -> Meeting {
            var meeting = Meeting.new(title: title, language: "en-US")
            meeting.createdAt = Self.anchor.adding(days: prepared).date
            meeting.startedAt = held.map { Self.anchor.adding(days: $0).date }
            meeting.status = .ready
            meeting.summary = "Budget"
            meeting.folderID = "p"
            try db.save(meeting)
            return meeting
        }
        try db.save(Folder(id: "p", name: "Project", position: 0))
        let early = try save("Prepared early sync", prepared: -5, held: 0)
        let between = try save("Between", prepared: -2, held: -2)
        var waiting = try save("Waiting", prepared: -9, held: nil)
        let app = AppState(database: db)
        #expect(app.meetings.map(\.title) == ["Prepared early sync", "Between", "Waiting"])
        #expect(ProjectBrief("p", app: app).sources.map(\.id) == [early.id, between.id, waiting.id])
        let groups = MeetingLibrary.dayGroups(from: app.meetings)
        #expect(groups.map { TaskDay($0.day).iso } == ["2028-03-15", "2028-03-13", "2028-03-06"])

        // Its recording starts.
        waiting.startedAt = Self.anchor.adding(days: 1).date
        #expect(app.update(waiting))
        #expect(app.meetings.map(\.title) == ["Waiting", "Prepared early sync", "Between"])
    }

    /// The latest of a series is the last one held, and never one held after the event.
    @Test func theLastOneOfASeriesIsTheLastHeld() {
        func meeting(prepared: Int, held: Int) -> Meeting {
            var meeting = Meeting.new(title: "Paper supplier review", language: "en-US")
            meeting.createdAt = Self.anchor.adding(days: prepared).date
            meeting.startedAt = Self.anchor.adding(days: held).date
            meeting.status = .ready
            meeting.summary = "Budget"
            return meeting
        }
        let event = CalendarMeeting(
            id: "e", title: "Paper supplier review", start: Self.anchor.date,
            end: Self.anchor.date.addingTimeInterval(3_600), joinURL: nil)
        let last = meeting(prepared: -9, held: -1)
        let rows = [meeting(prepared: -3, held: -3), last, meeting(prepared: -2, held: 1)]
        #expect(PreMeetingBrief.match(for: event, in: rows)?.meeting.id == last.id)
    }

    // Wednesday.
    private static let anchor = TaskDay(iso: "2028-03-15")!

    private static func review(_ tasks: [ActionItem], edit: (inout PlannedTask) -> Void = { _ in }) throws -> TaskReview.Item? {
        var meeting = Meeting.new(title: "Plan", language: "es-ES")
        meeting.createdAt = anchor.date
        try meeting.mergeProposedTasks(tasks)
        var saved = try PlannedTask.read(meeting.actionItemsJSON)
        edit(&saved[0])
        meeting.actionItemsJSON = try PlannedTask.encode(saved)
        var catalog = TaskCatalog()
        catalog.update(meetings: [meeting], personal: [])
        return TaskReview(entries: catalog.entries, today: anchor, interval: 7).items[.meeting(meeting.id, 0)]
    }

    @Test func theDayComesFromTheNotesAndNotFromTheText() throws {
        let text = "Enviar el 20 de marzo la muestra, antes de las 12"
        let item = try Self.review(try Self.tasks(
            #"{"status":"open","owner":"Tú","text":"\#(text)","due":"2028-03-22"}"#))
        #expect(item?.hint == TaskDateHint(day: TaskDay(iso: "2028-03-22")!))
        #expect(item?.hint?.phrase == nil && item?.hint?.help == "")
        #expect(item?.reason == .dateHint)
    }

    @Test(arguments: [
        "null", #""2028-02-30""#, #""2028-13-01""#, #""el viernes""#, #""2028-3-7""#, #""""#,
        "20280322", "true", #"["2028-03-22"]"#, #"{"day":"2028-03-22"}"#,
        // Before the meeting.
        #""2027-03-22""#,
    ])
    func aDayThatMakesNoSenseSuggestsNothingAndKeepsTheList(due: String) throws {
        let tasks = try Self.tasks("""
            {"status":"open","owner":"Tú","text":"Enviar la muestra el 22 de marzo","due":\(due)},
            {"status":"open","owner":"Marta","text":"Pagar el logo","due":"2028-03-17"}
            """)
        #expect(tasks.map(\.text) == ["Enviar la muestra el 22 de marzo", "Pagar el logo"])
        #expect(tasks.last?.due?.iso == "2028-03-17")
        let item = try #require(try Self.review(tasks))
        #expect(item.hint == nil && item.reason == nil)
    }

    @Test func aTaskRewrittenByThePersonLosesTheDayOfTheOldWords() throws {
        let tasks = [ActionItem(text: "Enviar la muestra el 22 de marzo", owner: "Tú", due: TaskDay(iso: "2028-03-22"))]
        let rewritten = try Self.review(tasks) { $0.original = $0.action; $0.text = "Enviar la muestra el 24 de marzo" }
        #expect(rewritten != nil && rewritten?.hint == nil)
        let reassigned = try Self.review(tasks) { $0.original = $0.action; $0.owner = "Marta" }
        #expect(reassigned?.hint?.day.iso == "2028-03-22")
    }

    @Test func savedTasksKeepTheirDatesAndTheDayStaysInTheApp() throws {
        let old = #"[{"text":"Enviar la muestra el viernes","owner":"Tú"}]"#
        var meeting = Meeting.new(title: "Plan", language: "es-ES")
        meeting.createdAt = Self.anchor.date
        meeting.actionItemsJSON = old
        try meeting.mergeProposedTasks([ActionItem(text: "Enviar la muestra el viernes", owner: "Tú", due: TaskDay(iso: "2028-03-20"))])
        #expect(meeting.actionItemsJSON == old)
        var catalog = TaskCatalog()
        catalog.update(meetings: [meeting], personal: [])
        let review = TaskReview(entries: catalog.entries, today: Self.anchor, interval: 7)
        #expect(review.items[.meeting(meeting.id, 0)]?.hint?.day.iso == "2028-03-17")

        let shared = try #require(ActionItem.encodeList([ActionItem(text: "Call", owner: "Leo", due: Self.anchor)]))
        #expect(!shared.contains("due"))
    }

    /// An invented meeting with one example of each mistake, answered by a real
    /// provider: `GRANIPA_LIVE_NOTES=codex swift test --filter inventedMeeting`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GRANIPA_LIVE_NOTES"] != nil))
    func inventedMeetingGivesOnlyItsRealTasks() async throws {
        let transcript = """
            [0:02] Me: ¿Ves la maqueta? Te la enseño en pantalla.
            [0:09] Marta: Sí, ya la veo, queda muy bien. Nosotros seguimos pintando la fachada, como te conté.
            [0:20] Me: Genial. Pues te mando el presupuesto de las camisetas mañana, antes de que salgas de viaje, si te parece.
            [0:28] Marta: Perfecto. Yo lo hablo con mi socio y te digo algo.
            [0:35] Me: Si lo aprobáis, hacemos el pedido, lo montamos y os paso factura a los quince días.
            [0:44] Marta: Eso. Y lo del logo es aparte: pásame el importe y te lo pago el viernes. Por cierto, la imprenta de Julio, creo que se ha mudado de local. Pregúntale.
            [0:52] Me: Ah, pues no lo sabía. Vale.
            [0:58] Marta: Yo también tengo que buscar piso, que se me acaba el contrato, pero eso es otra historia.
            [1:07] Me: Bruno, la cerradura del almacén está rota, hay que cambiarla. De momento usad la puerta de atrás.
            [1:15] Bruno: Vale, por detrás. ¿La cambias tú?
            [1:19] Me: Sí, la cambio yo cuando vuelva.
            [1:24] Me: Bruno, tú que llevas la web: cuando un pedido cambie de dirección tiene que saltar un aviso, no anularse.
            [1:33] Bruno: Vale, lo añado.
            [1:36] Me: Y los filtros de la tienda los mejoraremos la semana que viene, cuando acabes eso.
            [1:42] Bruno: De acuerdo.
            [1:45] Me: Para las fotos: rosa, por ejemplo, de la uno a la diez. Y Bruno, de la once al final.
            [1:54] Rosa: Hecho, yo de la uno a la diez.
            [1:58] Me: Los dos tenéis que seguir cuidando el escaparate, como cada día.
            [2:04] Me: Marta, tú y yo tenemos que llamar cada uno a un proveedor de tela: yo al de Oporto y tú al de Vigo.
            [2:12] Marta: Sí, yo llamo al de Vigo.
            [2:16] Marta: Pues la bici del lunes azul que no cuadra con lo de.
            [2:21] Me: Hablamos luego, que tengo otra llamada con Iván. Chao.
            [2:25] Marta: Chao, chao.
            """
        let prompt = EnhancementService.buildPrompt(
            template: MeetingTemplate.builtins[0], notes: "", transcript: transcript, date: Self.anchor.date)
        let provider = try #require(ProcessInfo.processInfo.environment["GRANIPA_LIVE_NOTES"])
        let raw = try await LLMService.generate(providerID: provider, prompt: prompt, fast: true)
        let tasks = try #require(try EnhancementService.parse(raw).actionItems)
        func owners(_ word: String) -> [TaskOwner] {
            tasks.filter { $0.text.localizedCaseInsensitiveContains(word) }.map { TaskOwner($0.owner) }
        }
        let list = Comment(rawValue: tasks.map { "\($0.owner ?? "—"): \($0.text) [\($0.due?.iso ?? "")]" }.joined(separator: "\n"))
        #expect(owners("Julio") == [.mine], list)
        #expect(owners("cerradura") == [.mine], list)
        #expect(Set(owners("aviso").map(\.key)) == ["bruno"], list)
        #expect(owners("filtros") == [.other("Bruno")], list)
        #expect(owners("Oporto") == [.mine], list)
        #expect(owners("Vigo") == [.other("Marta")], list)
        #expect(owners("socio") == [.other("Marta")], list)
        #expect(Set(owners("fotos").map(\.key)) == ["rosa", "bruno"], list)
        let quote = tasks.first { TaskOwner($0.owner) == .mine && $0.text.contains("presupuesto") }
        #expect(quote?.due?.iso == "2028-03-16", list)
        let payment = tasks.first { TaskOwner($0.owner) == .other("Marta") && $0.text.contains("logo") }
        #expect(payment?.due?.iso == "2028-03-17", list)
        for word in ["factura", "maqueta", "fachada", "piso", "escaparate", "bici", "Iván"] {
            #expect(owners(word).isEmpty, list)
        }
        // The amount for the logo may come as its own task.
        #expect((11...12).contains(tasks.count), list)
    }

    /// Sentences where the day is easy to get wrong, answered by a real provider.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GRANIPA_LIVE_NOTES"] != nil))
    func inventedMeetingGivesTheDayOfEachTask() async throws {
        let transcript = """
            [0:02] Me: Marta, tú me pagas las camisetas cuando te pase el total, ¿no? Como referencia, el cobro anterior fue el del día 22.
            [0:12] Marta: Sí, yo te pago las camisetas en cuanto me digas el total.
            [0:18] Me: Y el catálogo lo envío hoy a 3 clientes, sin falta.
            [0:25] Marta: Perfecto. Yo te entrego las telas el 22 de marzo o el 23 de marzo, aún no lo sé.
            [0:34] Me: Vale. Bruno, el escaparate lo tienes que dejar montado antes de las 12 del 22 de marzo.
            [0:43] Bruno: Hecho, lo monto yo.
            [0:47] Me: Rosa, imprime los folletos para la feria del 20 de marzo, por favor.
            [0:54] Rosa: Vale, los imprimo yo.
            [0:58] Me: Bruno, y las fotos de la web súbelas el viernes, antes de irte.
            [1:05] Bruno: Sí, las subo el viernes.
            [1:09] Rosa: Yo cambio los precios de la web la semana que viene.
            [1:15] Me: Genial, gracias.
            """
        let prompt = EnhancementService.buildPrompt(
            template: MeetingTemplate.builtins[0], notes: "", transcript: transcript, date: Self.anchor.date)
        let provider = try #require(ProcessInfo.processInfo.environment["GRANIPA_LIVE_NOTES"])
        let raw = try await LLMService.generate(providerID: provider, prompt: prompt, fast: true)
        let tasks = try #require(try EnhancementService.parse(raw).actionItems)
        let list = Comment(rawValue: tasks.map { "\($0.owner ?? "—"): \($0.text) [\($0.due?.iso ?? "")]" }.joined(separator: "\n"))
        for (word, day) in [("camisetas", nil), ("catálogo", "2028-03-15"), ("telas", nil), ("escaparate", "2028-03-22"),
                            ("folletos", nil), ("fotos", "2028-03-17"), ("precios", nil)] as [(String, String?)] {
            let task = tasks.first { $0.text.localizedCaseInsensitiveContains(word) }
            #expect(task != nil && task?.due?.iso == day, list)
        }
    }
}
