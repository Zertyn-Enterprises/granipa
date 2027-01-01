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
    }

    // Wednesday.
    private static let anchor = TaskDay(iso: "2028-03-15")!

    @Test(arguments: [
        // A condition or a "before" elsewhere in the sentence.
        ("Enviar el panel a Marta hoy, después de terminar la portada.", "2028-03-15"),
        ("Publicar las fotos el 17 de marzo, antes de que llegue el equipo.", "2028-03-17"),
        ("Have the laptops ready by March 16 and wait for your go-ahead before buying two more.", "2028-03-16"),
        ("Si Leo da el visto bueno, enviar el contrato el viernes.", "2028-03-17"),
        ("Join the follow-up call on March 20 if Marta asks for it.", "2028-03-20"),
        ("Revisar el vídeo antes de la reunión y enviarlo el lunes", "2028-03-20"),
        // Full dates.
        ("Enviar a Leo el presupuesto el viernes 17 de marzo de 2028", "2028-03-17"),
        ("Send the quote by Friday, March 24th", "2028-03-24"),
        ("Send the quote no later than March 24", "2028-03-24"),
        ("Entregar la maqueta antes del 24 de marzo", "2028-03-24"),
        ("Pagar la reserva el día 3", "2028-04-03"),
        ("Send the files by the 28th", "2028-03-28"),
        ("Enviar el acta mañana por la mañana", "2028-03-16"),
        // Two days: the one for the task wins over the one it is for.
        ("Enviar la propuesta el 17 de marzo para la demo del 20 de marzo", "2028-03-17"),
        // A quantity is not a second day.
        ("Enviar hoy a 3 clientes", "2028-03-15"),
        ("Enviar el 17 de marzo a 3 clientes", "2028-03-17"),
        ("Enviar el día 17 a 3 clientes", "2028-03-17"),
        ("Send the samples on March 17 to 3 clients", "2028-03-17"),
        ("Send today and 2 more on request", "2028-03-15"),
        ("Order the fabric today to have it for the ~March 30 fair", "2028-03-15"),
        // An hour is not another event.
        ("Entregar antes de las 12 del 22 de marzo", "2028-03-22"),
        ("Entregar antes de las 18:30 del viernes", "2028-03-17"),
        ("Entregar antes de las 9 de la mañana del día 22", "2028-03-22"),
        ("Entregar antes del mediodía del 22 de marzo", "2028-03-22"),
        ("Entregar antes de las 12 de hoy", "2028-03-15"),
        ("Enviar hoy antes de las 12", "2028-03-15"),
        ("Deliver before 5 pm on Friday", "2028-03-17"),
        ("Deliver before 5 p.m. on March 22", "2028-03-22"),
        ("Deliver by noon tomorrow", "2028-03-16"),
        ("Deliver by the end of Friday", "2028-03-17"),
        ("Pagar la reserva el día 3 de mayo", "2028-05-03"),
        ("Send today the quote for the demo on Friday", "2028-03-15"),
        ("Hold the follow-up call on Monday", "2028-03-20"),
        ("Enviar el 17 de marzo los folletos para la feria del 20 de marzo", "2028-03-17"),
        ("Rehacer el 17 de marzo la gráfica desde enero hasta el 6 de marzo", "2028-03-17"),
        ("Tienes hasta el 17 de marzo para enviarlo", "2028-03-17"),
        ("Start posting by March 16, before Leo shows it on March 28", "2028-03-16"),
    ])
    func clearDayIsSuggested(text: String, day: String) {
        #expect(TaskDateHint.find(text, from: Self.anchor)?.day.iso == day)
    }

    @Test(arguments: [
        "Publish if approved by Monday",
        "Comprobar si podéis empezar el 28 de marzo",
        "Montar los equipos a partir del 26 de marzo",
        "Use the new account from March 20",
        "Avisar a Marta cuando llegue el pedido el lunes",
        "Deliver on March 17 or by March 20",
        "Have the operators ready on March 16 or 17",
        "Tener listos los equipos el 16 o 17 de marzo",
        "Print the leaflets for Leo's presentation to Ana on March 20",
        // Two alternatives, however they are written.
        "Entregar el 22 de marzo o 23 de marzo",
        "Entregar el 22 de marzo o el 23 de marzo",
        "Entregar el 22 o el 23 de marzo",
        "Entregar entre el 20 y el 23 de marzo",
        "Entregar el 22 y 23 de marzo",
        "Entregar hoy o mañana", "Entregar el lunes o martes", "Entregar el lunes o martes 21 de marzo",
        "Empezar el 28 de marzo o a principios de abril",
        "Deliver by March 22 or 23", "Deliver by March 22 or March 23", "Deliver on Friday or Monday",
        "Deliver tonight or tomorrow morning", "Deliver Monday or by March 24",
        "Deliver on March 22-23", "Deliver on March 22 to 24",
        // The day of something else.
        "Enviar el pago cuando llegue el presupuesto, con el cobro del día 22 como referencia",
        "Enviar el pago, con el 22 de marzo como referencia",
        "Preparar la demo del 20 de marzo", "Preparar las notas para la reunión del lunes",
        "Prepare the notes for Leo's meeting with Ana on March 20", "Imprimir los folletos para la feria el lunes",
        "Prepare the notes for the March 20 demo", "Paint the 3rd floor", "Leave the keys on the 3rd floor",
        "Retomar los filtros la semana del 20 de marzo",
        "Revisar lo que pasó el lunes pasado",
        "Update today's list", "Llamar por la mañana", "¿Enviar el viernes?", "Send the quote this week",
    ])
    func unclearDayIsNotSuggested(text: String) {
        #expect(TaskDateHint.find(text, from: Self.anchor) == nil)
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
        let list = Comment(rawValue: tasks.map { "\($0.owner ?? "—"): \($0.text)" }.joined(separator: "\n"))
        #expect(owners("Julio") == [.mine], list)
        #expect(owners("cerradura") == [.mine], list)
        #expect(Set(owners("aviso").map(\.key)) == ["bruno"], list)
        #expect(owners("filtros") == [.other("Bruno")], list)
        #expect(owners("Oporto") == [.mine], list)
        #expect(owners("Vigo") == [.other("Marta")], list)
        #expect(owners("socio") == [.other("Marta")], list)
        #expect(Set(owners("fotos").map(\.key)) == ["rosa", "bruno"], list)
        let quote = tasks.first { TaskOwner($0.owner) == .mine && $0.text.contains("presupuesto") }
        #expect(quote.flatMap { TaskDateHint.find($0.text, from: Self.anchor) }?.day.iso == "2028-03-16", list)
        let payment = tasks.first { TaskOwner($0.owner) == .other("Marta") && $0.text.contains("logo") }
        #expect(payment.flatMap { TaskDateHint.find($0.text, from: Self.anchor) }?.day.iso == "2028-03-17", list)
        for word in ["factura", "maqueta", "fachada", "piso", "escaparate", "bici", "Iván"] {
            #expect(owners(word).isEmpty, list)
        }
        // The amount for the logo may come as its own task.
        #expect((11...12).contains(tasks.count), list)
    }
}
