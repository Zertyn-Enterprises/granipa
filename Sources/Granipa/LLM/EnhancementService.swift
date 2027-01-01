import Foundation

struct EnhancementResult: Codable, Sendable {
    var title: String?
    var summary: String?
    var enhancedNotes: String?
    var actionItems: [ActionItem]?
    var emailDraft: String?

    enum CodingKeys: String, CodingKey {
        case title
        case summary
        case enhancedNotes = "enhanced_notes"
        case actionItems = "action_items"
        case emailDraft = "email_draft"
    }
}

extension EnhancementResult {
    /// The model lists every candidate with its status before it chooses; only
    /// what is still pending when the meeting ends becomes a task.
    private struct Candidate: Decodable {
        /// A day that does not exist or cannot be read is no day.
        struct Due: Decodable {
            let day: TaskDay?
            init(from decoder: Decoder) throws {
                day = (try? decoder.singleValueContainer().decode(String.self)).flatMap(TaskDay.init(iso:))
            }
        }

        let text: String?
        let owner: String?
        let done: Bool?
        let status: String?
        let due: Due?

        var item: ActionItem? {
            guard let text, text.contains(where: { !$0.isWhitespace }),
                  status.map({ $0.lowercased() == "open" }) ?? true else { return nil }
            let name = owner?.replacingOccurrences(of: "[unclear]", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // "Them" labels whoever could not be told apart, so it is nobody.
            let nobody = name?.lowercased() == "them" || TaskOwner(name) == .unassigned
            return ActionItem(text: text, owner: nobody ? nil : name, done: done, due: due?.day)
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        summary = try values.decodeIfPresent(String.self, forKey: .summary)
        enhancedNotes = try values.decodeIfPresent(String.self, forKey: .enhancedNotes)
        actionItems = try values.decodeIfPresent([Candidate].self, forKey: .actionItems)?.compactMap(\.item)
        emailDraft = try values.decodeIfPresent(String.self, forKey: .emailDraft)
    }
}

enum EnhancementError: LocalizedError {
    case noJSONObject

    var errorDescription: String? {
        "The model response did not contain a JSON object."
    }
}

enum EnhancementService {
    static func transcriptText(segments: [TranscriptSegment]) -> String {
        segments
            .sorted { $0.startSeconds < $1.startSeconds }
            .map { segment in
                let raw = segment.startSeconds
                let total = raw.isFinite ? max(0, Int(raw)) : 0
                let stamp = String(format: "%d:%02d", total / 60, total % 60)
                return "[\(stamp)] \(segment.speaker): \(segment.text)"
            }
            .joined(separator: "\n")
    }

    static func prompt(for meeting: Meeting, segments: [TranscriptSegment], template: MeetingTemplate?) -> String {
        buildPrompt(
            template: template, notes: meeting.notesMarkdown, transcript: transcriptText(segments: segments),
            vocabulary: Glossary.current(), date: meeting.heldAt)
    }

    static func buildPrompt(
        template: MeetingTemplate?,
        notes: String,
        transcript: String,
        vocabulary: [String] = [],
        date: Date? = nil
    ) -> String {
        let templateSection = template.map {
            "\n## Report structure for this meeting type (follow it exactly)\n\($0.prompt)\n"
        } ?? ""
        let vocabularySection = Glossary.promptSection(terms: vocabulary)
        let notesSection = notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "(none)" : notes
        let dateSection = date.map { "\n## Meeting date\n\(longDay($0))\n" } ?? ""
        return """
            You are an elite chief-of-staff who writes meeting reports that people forward \
            to their boss unedited. Below is a meeting transcript with speaker labels and \
            timestamps, plus the rough notes the user typed live during the meeting.
            \(templateSection)\(vocabularySection)
            \(perspectiveSection)

            Non-negotiable quality rules:
            - Be specific. Keep every number, amount, date, deadline, name and metric exactly \
            as said. Never replace specifics with vague summaries.
            - Zero filler or meta-language. Never write "the team discussed", "various topics \
            were covered", "an interesting point was raised" or anything of that family. \
            Every sentence must carry information.
            - State only what the transcript or notes support. Never invent details, \
            attendees or agreements. If something important is half-heard or ambiguous, \
            keep it and mark it [unclear].
            - The transcript comes from speech recognition: silently fix obvious \
            mis-transcriptions using context; render proper nouns as faithfully as you can.
            - The user's rough notes are the strongest signal of what mattered to them: \
            give their points priority and depth, expand each with details from the \
            transcript, and keep their structure and emphasis where it exists. If there are \
            no notes, build the report entirely from the transcript.
            - Quote verbatim when exact wording matters (commitments, pushback, strong \
            reactions, pricing).
            - Notes house style: "## Heading" per topic, then short nested bullets \
            (two-space indent for sub-points). One fact per bullet, fragments over full \
            sentences. Never prose paragraphs inside "enhanced_notes".
            - Zero duplication: "summary" and "enhanced_notes" must not repeat each other. \
            The notes start directly at the first topic section - no intro, no TL;DR, no \
            recap - and no fact appears twice anywhere in the report.

            \(actionItemsSection)

            \(outputFormatSection)

            Write all output in the dominant language of the meeting (e.g. English or Spanish).
            \(dateSection)
            ## User's rough notes
            \(notesSection)

            ## Transcript
            \(transcript)
            """
    }

    /// "Me" is the reader: the report talks to them, the email speaks for them.
    static let perspectiveSection = """
        Perspective: the speaker labelled "Me" is the reader of this report — the user \
        who recorded the meeting. Address them in the second person in "title", \
        "summary", "enhanced_notes" and "action_items" ("you" in English, "tú" in \
        Spanish: "Acordaste enviar el presupuesto el lunes"), never in the third person \
        and never as "Me", "the user" or "el usuario". An action item they own has \
        owner "You" (or "Tú" in Spanish). Other speakers keep their names or labels. \
        The "email_draft" is sent by the reader, so it is written in the first person \
        ("Te envío el presupuesto el lunes").
        """

    private static func longDay(_ date: Date) -> String {
        var style = Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: TaskDay.calendar)
        style.timeZone = TaskDay.calendar.timeZone
        return date.formatted(style.weekday(.wide).month(.wide).day().year())
    }

    /// What counts as a task, whose it is and how it is written. `parse` keeps
    /// the "open" ones.
    static let actionItemsSection = """
        ## Action items
        The reader relies on this list to know what they have to do and what other people \
        have to do for them. A wrong entry does as much harm as a missing one.

        First go through the transcript from beginning to end and list every candidate: \
        each promise, each request or instruction somebody was given, each errand, \
        including small ones said in passing ("ask her about it", "that door needs a new \
        lock", "it should warn us when that happens"). Leave out what people simply explained, \
        showed or tried while talking. Then, for each one, check everything said \
        afterwards and set "status" to where it stands when the meeting ends:
        - "open": in this conversation somebody took it on or was told to do it, it is a \
        specific job that can be finished, and it is still pending. Somebody in the \
        meeting will expect to hear that it is done.
        - "done": it was finished or solved during the meeting itself, or somebody \
        answered that it already was.
        - "dropped": somebody refused it, cancelled it or decided something that makes it \
        unnecessary. Making do with something else ("use the side door meanwhile") is not \
        a job and does not cancel the repair, which stays "open".
        - "conditional": a later phase that only exists if a deal that is still unsettled \
        goes ahead (its orders, invoices, payments, launch). The steps that settle the \
        deal, such as sending the quote or asking the partner, are "open", and so is \
        what people agreed to choose, prepare or share meanwhile, even if the price is \
        still to be settled. A firm promise is "open" too although it has to wait for \
        another job ("tell me the amount and I'll transfer it on Friday").
        - "background": work somebody only reports on, because it was already under way or \
        planned before this meeting ("we are repainting the shop", "I'm seeing the bank \
        this afternoon"), or because it is up to somebody who is not here ("she has to \
        ask her boss").
        - "routine": the usual way of working, a standing role, how a process works, or an \
        aim or strategy for the business that nobody could tick off after one piece of \
        work, even if somebody answers "I will" or is already working on it ("keep the shop \
        tidy", "get more customers", "improve all we can", "make a big effort in the \
        spring", "I'm here if you need me").
        - "repeated": another item already covers it. Reporting back on a job, \
        confirming a detail of it, giving feedback when it arrives and its later steps \
        belong to that job.
        - "courtesy": greetings, goodbyes, "talk later", or the next call on the agenda.
        - "unrelated": somebody's own business that the reader neither does nor waits for, \
        even if they say they will do it ("I have to renew my passport").
        - "unclear": you would have to guess what the job is. If only a detail is garbled, \
        keep the job and mark the detail [unclear].
        Ideas, hopes ("we should go there some day") and options under discussion are not \
        open until somebody takes them on: "we could", "we have to" or agreeing that it is \
        a good idea is not enough.

        "owner" is whoever has to do the job, not whoever asked for it or benefits from it:
        - Work it out from the words: "I'll send it" belongs to the speaker, "send it to \
        me" to the person being spoken to. When somebody hands out work by name, each part \
        belongs to the person named. Speech recognition may write a name as an ordinary \
        word: "rose, for instance, the ground floor. Ana, upstairs" gives work to Rose and Ana.
        - "We" is not a reason to leave it empty: it belongs to the person in the \
        conversation who does that kind of work or, if it is about one side's own work, to \
        the one who says it. When somebody briefs the person who builds it, it belongs to \
        the person briefed.
        - Speaker labels can be wrong. When two labels say nearly the same words at nearly \
        the same time, one is an echo of the other: credit the fuller version. When a label \
        contradicts the conversation, trust the conversation.
        - When two people each have to do a part, write one item per person with their part.
        - Write only the person's name. When a whole team or everybody in the call was \
        given the job, name the group ("The designers"). Use null when the transcript \
        leaves a real doubt: the app will ask the reader. Never guess.

        "text" has to be clear to somebody who was not in the meeting:
        - One item per result, with all its steps, also when it comes up again later.
        - Start with the verb, and name the thing and the person it is for. In Spanish \
        use the infinitive ("Enviar a Ana el presupuesto").
        - "You" and "your" ("tú", "te", "tu") always mean the reader, also in tasks that \
        belong to others. Name everybody else.
        - Say only what was asked. Do not add requirements, tools, reasons or conditions, \
        and do not attribute one person's business to another.
        - When a day was said for the job, write it as a calendar date worked out from the \
        meeting date, next to the verb: "by May 18", "el 18 de mayo". Never \
        "today", "tomorrow" or only a weekday. When nobody named a day ("now", "right away", \
        "as soon as possible"), do not write one. When only a week or a month was said, \
        write that and no day ("in the week of May 4", "in June").

        "due" is the one day the job has to be done by, as "YYYY-MM-DD", worked out from \
        the meeting date. An hour does not change it: "before noon on May 18" is May 18. \
        Use null when no day was said, when only a week or a month was, when there are two \
        possible days ("the 18th or the 19th") and whenever you doubt. The day of something \
        else is not the day of the job: the event it is for, a payment or a date mentioned \
        as a reference, or the day from which something can start.
        """

    /// The JSON contract `parse` reads.
    static let outputFormatSection = """
        Respond with ONLY a single JSON object - no markdown fences, no commentary. \
        It must be valid JSON: escape every double quote and line break inside string \
        values, and use single quotes for any speech you quote verbatim. \
        Use exactly these keys:
        - "title": specific and content-bearing, max 8 words. Never generic like \
        "Team meeting" or "Weekly sync".
        - "summary": 2-4 sentences a busy executive could read instead of attending. \
        Lead with the most consequential outcome, not with context.
        - "enhanced_notes": the full report in markdown, following the report structure \
        above when one is given.
        - "action_items": array with every candidate in the order it came up, following \
        "Action items" above. The "open" ones are {"quote": string, "status": "open", \
        "owner": string or null, "text": string, "due": "YYYY-MM-DD" or null}; the rest are only {"quote": string, \
        "status": string}. "quote" is the few words, 12 at most, that show who takes the job on.
        - "email_draft": ready-to-send follow-up email: 2-3 sentence recap leading with \
        decisions, then a bullet list of next steps with owners. No pleasantry padding.
        """

    static func parse(_ raw: String) throws -> EnhancementResult {
        let decoder = JSONDecoder()
        var lastError: Error = EnhancementError.noJSONObject
        for candidate in candidateJSONObjects(in: raw) {
            if let result = try? decoder.decode(EnhancementResult.self, from: Data(candidate.utf8)) {
                return result
            }
            // Models routinely emit raw newlines/tabs inside the multi-line markdown of
            // `enhanced_notes`; strict JSON forbids unescaped control characters, so escape
            // them and retry before giving up.
            do {
                return try decoder.decode(
                    EnhancementResult.self,
                    from: Data(escapingRawControlCharacters(in: candidate).utf8))
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func candidateJSONObjects(in raw: String) -> [String] {
        var candidates: [String] = []
        if let start = raw.firstIndex(of: "{"),
            let end = raw.lastIndex(of: "}"),
            start < end
        {
            candidates.append(String(raw[start...end]))
        }
        // Scan balanced top-level `{ ... }` spans in case surrounding model
        // commentary contains stray braces outside the JSON payload.
        var depth = 0
        var inString = false
        var escaped = false
        var objectStart: String.Index?
        var index = raw.startIndex
        while index < raw.endIndex {
            let ch = raw[index]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" {
                    if depth == 0 { objectStart = index }
                    depth += 1
                } else if ch == "}", depth > 0 {
                    depth -= 1
                    if depth == 0, let start = objectStart {
                        let span = String(raw[start...index])
                        if candidates.first != span {
                            candidates.append(span)
                        }
                        objectStart = nil
                    }
                }
            }
            index = raw.index(after: index)
        }
        return candidates
    }

    /// Best-effort readable text when `parse` fails: the raw model reply, with a
    /// wrapping markdown code fence stripped so the user keeps the report.
    static func salvagedReport(from raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func escapingRawControlCharacters(in json: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(json.unicodeScalars.count)
        var inString = false
        var escaped = false
        for scalar in json.unicodeScalars {
            if escaped {
                out.append(scalar)
                escaped = false
                continue
            }
            switch scalar.value {
            case 0x5C where inString:  // backslash opens an escape sequence
                out.append(scalar)
                escaped = true
            case 0x22:  // an unescaped double quote toggles string state
                out.append(scalar)
                inString.toggle()
            case 0..<0x20 where inString:  // raw control char is illegal inside a JSON string
                switch scalar.value {
                case 0x0A: out.append(contentsOf: "\\n".unicodeScalars)
                case 0x0D: out.append(contentsOf: "\\r".unicodeScalars)
                case 0x09: out.append(contentsOf: "\\t".unicodeScalars)
                default: out.append(contentsOf: String(format: "\\u%04x", scalar.value).unicodeScalars)
                }
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }
}
