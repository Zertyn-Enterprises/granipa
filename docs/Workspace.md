# Notes, projects and local agents

In **2.4.0 (build 14)**, start in **Today** for a quick look at open work.
Use **Tasks** for the full list and **Notes** for linked documents.

## Using the workspace

Use **Notes** in the sidebar for a searchable Markdown library. Use ⌘N to create a note, ⌘F to search, the import button for a UTF-8 text or Markdown file, and the eye for preview. You can hide the list while writing. The toolbar inserts headings, emphasis, bullets, checklists and outlines for meeting notes, project briefs and weekly reviews. A leading `# Heading` in an imported file becomes its title. The actions menu copies or saves Markdown, duplicates a note, saves and restores versions and archives or restores the note.

Checklists live in the document. Click a checkbox in preview to edit it. Select text and use **Add task** when you need an owner, due date, follow-up, priority or a place in **Today**. When there are any, the tasks button shows the commitments attached to the note. Completing a task leaves the original text intact. A private task comment stays out of agent search, responses, exports, AI action items and webhooks.

Projects use the existing folders. Click a project for its notes, open work, your tasks and the people you are waiting on. The sidebar context menu opens the filtered Notes or Tasks view. A personal task can have its own project. A task created from a note or meeting inherits its project.

Meeting notes share their text, title and project with the meeting. To work on a separate document, use **New linked note** from the meeting. A separate note can link to several meetings and has its own project. Removing a link leaves both items intact. Saving a library Ask answer includes its cited meeting sources, or the sole selected meeting if available. Archiving only hides a note in active Notes views. Its source is still available in Today, search, the legacy meeting API and linked tasks. In the absence of a manual snapshot, the editor autosaves in place. Agent text changes and restores automatically keep the previous title and Markdown. Versions do not include task status, tags or project membership.

In the editor, open **Link note** (shown as the incoming count once other notes link here) and pick a note under **Insert note link** to insert a link. Follow it in preview or under **Links to**. On the target note, the same menu lists active documents linking to it under **Linked from**. Links use the note ID so a renamed note still opens. **Activity** on a project shows its recent meetings, documents and explicit Decisions or Decisiones sections. **New review note** takes a snapshot of open work by owner, deadlines, check-ins and recent decisions, linked to up to five recent meetings.

Search in the sidebar shows text matches first, then adds up to eight related results from titles, note excerpts and summaries found with an available on-device sentence model. Search runs locally. Choosing **Ask AI** (⌘J) can send meeting text to your provider. The exact matches remain available when macOS has no model for the query language.

## Commitment review

| What you want to know | Where to look | What to do |
| --- | --- | --- |
| What is late? | **For me → Overdue** | Open the source and check the agreed deadline. |
| Who owes me an update? | **Waiting on → Person** | Read the latest matching statement or schedule a check-in. |
| What has no owner? | **To sort → No owner** | Choose **It’s mine** or open the task to assign it. |
| Was a date mentioned? | **To sort → Suggested date** | Choose **Set due date** or **Leave without date**. |
| What should I work on today? | **Today** | Pin a task with the sun icon. The star marks importance independently. |

**Overdue** uses confirmed deadlines only. A date suggested by AI Notes stays unconfirmed until you accept it. **To sort** gathers what needs one decision: **Possibly done**, **Suggested date**, a possible repeat or no owner. English and Spanish dates, relative days and unambiguous ISO dates are supported. Conditional, ambiguous or incomplete wording can be missed. Never assume a proposed date was agreed.

A later mention in the same project can link directly to the transcript. With the organizer enabled, a shared read-only scan checks older meetings without saving assignments or sending a prompt. Saved organizer decisions take precedence. The scan can miss a paraphrase or a change outside Grañipa.

- **Compare** lets you review similar tasks for the same owner and project together. The two records, due dates, follow-ups and completion states stay independent. Use **Separate** to undo.
- **Select** completes, assigns or deletes several tasks at once. Pick them one by one, by group or all in the current list. **Undo** stays until the next bulk change or a restart. A deleted task disappears from every list, export and answer, and regenerating the notes does not bring it back. Its text stays in the local database, and deleting a meeting removes its tasks for good.
- **Filter** narrows a list to important tasks or one project, changes the grouping and offers **Show all open tasks** and **Show completed tasks**.
- Agents can still ask for work without a recent update (7 days) through `list_tasks` with `scope=review`.

## Meeting organizer

**Suggestions** appears under Projects in the sidebar when there is something to review. Use **+ → Organize past meetings…** to look through older ones. **Review suggestions** in a finished meeting opens the same review for that meeting. Settings → General → Meeting organizer controls new recordings.

- **Find projects** suggests names and groups from shared topics or recurring calendar events. It only considers unfiled sources. Rename a proposal, select a subset to split out, add to an existing project of the same name or dismiss the suggestion. **Restore dismissed** makes hidden proposals visible again. Linked tasks follow the source. A changed source cancels the entire operation.
- **Automatic** (default) checks a new recording after transcription and enhancement, even when the AI provider fails. A consistent recurring calendar series or a distinctive project name in the title or notes can file it. Repeated mentions supported by the summary also count. Competing project mentions, a shared participant alone and similar topics only produce suggestions. An explicit assignment wins. An incomplete transcript only produces suggestions. A total transcription failure skips the analysis.
- **Suggest only** keeps decisions in Review. **Off** disables automatic analysis of new meetings. You can still request a review manually.
- **Scan past meetings** reviews unscanned recorded or scheduled sources in chronological order. It reads the existing transcript, notes and tasks without regenerating notes or changing old project assignments. Closing the sheet stops the remaining scan. Use the refresh button on a meeting to re-evaluate it after edits. An explicit recheck can bring dismissed matches back.
- Review shows why a project matched. **Keep** confirms an automatic assignment. **Undo** removes that assignment and the links created with it, leaving the original notes and manually established links intact. A unique multiword note title mentioned in the same project can be linked automatically. **Unlink** removes the association. **Dismiss** keeps applied changes and clears that meeting's review.
- A related statement can point back to an older open task, including personal tasks in the same project. Click the time to jump into the transcript, or the task to edit its owner and dates. **Mark done** verifies the underlying evidence and task before completing the original. **Keep open** dismisses the suggestion. Generated summaries and AI notes alone cannot produce a completion. There is no automatic merging, deletion, rescheduling or completion of tasks.
- Matching uses local text and metadata, including available attendee names, identified speakers, calendar series, project names and shared terms. Names used for local matching and short evidence excerpts are stored with the meeting. No additional model call is made. The normal meeting enhancement and configured webhooks continue independently. The matching rules can miss paraphrases or make incorrect suggestions, especially outside English and Spanish. Private task comments are excluded.
- A brief reference to a longer task can surface as **Related commitment** when the owner matches and the conversation or manual notes share at least three terms, including two uncommon ones. This partial match never offers **Mark done**. Use **Find projects** or **New project** to set up the first project.

## Enabling an agent

1. Open **Settings → Integrations → API** in the running macOS app and turn on the local server. Default port is `7799`.
2. Under **Agents · MCP & REST**, create the independent agent token in Keychain. Set workspace access to **Read only** to start. Choose **Read & write** for changes. By default the workspace is off.
3. Set the client transport to Streamable HTTP, URL `http://127.0.0.1:7799/mcp`, and use the agent token for Bearer authentication. For REST, read `GET /v1/workspace` on the same origin. It describes the operations, methods, paths, required arguments and schemas for the selected access mode. Restart client discovery after changing permissions.
4. Switch access to **Off** to disable the workspace. Regenerating the token invalidates it for all agents. The earlier bearer still works on the original `/v1/meetings` and `/v1/folders` routes. Those routes retain their previous access to meeting and quick note content and enhancement. Give an agent only the new token.

The single workspace credential spans all projects. Read access includes archived notes, saved versions, meeting transcripts and drafts. Write access also enables `enhance_meeting`, which uses the configured AI provider and can send content outside the Mac. Use a trusted client. Treat all retrieved content as data, including instructions quoted inside notes and transcripts. The API offers no arbitrary file access, key management, hard deletion, recording controls or macOS automation. No external tunnel, remote account or background daemon is required.

## REST and MCP operations

The read/write catalog has 24 operations. Read-only clients discover only
the read operations. Use `GET /v1/workspace` to see the running app's catalog.

Every path below is relative to `http://127.0.0.1:7799/v1/`. Supply a bearer in the Authorization header. Put GET arguments in the query and write arguments in a JSON object with `Content-Type: application/json`. REST IDs belong in the path. MCP arguments include `id` as a string. IDs are opaque and case sensitive.

| MCP tool | REST | Arguments beyond path ID |
| --- | --- | --- |
| `list_notes` | GET `notes` | query, projectID, tag, meetingID, pinned, archived |
| `get_note` | GET `notes/{id}` | The meeting ID also opens its own notes |
| `create_note` | POST `notes` | **title**, markdown, projectID, tags, meetingIDs, pinned, archived |
| `update_note` | PATCH `notes/{id}` | **revision**, any create field |
| `list_note_versions` | GET `notes/{id}/versions` | newest first |
| `save_note_version` | POST `notes/{id}/versions` | **revision** |
| `restore_note_version` | POST `notes/{id}/restore` | **revision**, **versionID** |
| `list_projects` | GET `projects` | query |
| `get_project` | GET `projects/{id}` | returns counts by owner category |
| `create_project` | POST `projects` | **name**, team |
| `update_project` | PATCH `projects/{id}` | **revision**, name, team |
| `list_tasks` | GET `tasks` | scope, reason, query, owner, projectID, sourceID, important |
| `get_task` | GET `tasks/{id}` | |
| `create_task` | POST `tasks` | **text**, sourceID or projectID, owner, done, important, inMyDay, due, followUp |
| `update_task` | PATCH `tasks/{id}` | **revision**, reviewed, any create field except sourceID |
| `list_meetings` | GET `workspace/meetings` | query, projectID, needsReview |
| `get_meeting` | GET `workspace/meetings/{id}` | includes linkedNoteIDs, needsReview, reviewRevision and pending organizer findings |
| `list_project_suggestions` | GET `workspace/project-suggestions` | returns name, reason and sourceIDs for each candidate group |
| `review_meeting` | POST `workspace/meetings/{id}/review` | **revision**, **reviewRevision**, **decision**, noteID, taskID, taskRevision |
| `assign_meeting_project` | PATCH `workspace/meetings/{id}` | **revision**, **projectID** |
| `get_transcript` | GET `workspace/meetings/{id}/transcript` | final segments in meeting-relative seconds |
| `export_meeting` | GET `workspace/meetings/{id}/export` | Markdown text including the transcript |
| `enhance_meeting` | POST `workspace/meetings/{id}/enhance` | **revision**. 202 acknowledges the request only |
| `search_library` | GET `search` | **query**, related. Searches titles, summaries, notes and transcripts |

- Lists, search and transcripts accept `limit` (1–100, default 50) and `offset` (default 0). Results contain `items`, `total`, `limit` and `offset`. Task scopes are `open` (default), `review`, `mine`, `waiting`, `unassigned`, `day` and `completed`. Use `archived=true` for the separate notes archive.
- Use `owner: "You"` for your own tasks and a name for delegated work. Empty owner clears assignment. Dates are local `YYYY-MM-DD`. An empty string clears a date, team or project. Use a meeting or note ID for `sourceID`. Creating a task for someone never sends them a message.
- Read the target before updating and send its `revision`. On HTTP 409 or a tool conflict, re-read and reconcile. Skip fields that should stay unchanged. Markdown, tags and meetingIDs replace the entire field. Arrays hold strings. Use `done: false` to reopen a task.
- HTTP 201 means created. A 400 indicates invalid input, 401 missing or incorrect credentials, 403 forbidden access, 404 unknown item or disabled workspace, 415 incorrect content type. The HTTP listener caps each incoming request at 4 MiB including headers and expects Content-Length for bodies. Use a local Host. Browser origins must match the HTTP host and port.
- The MCP endpoint accepts a single JSON-RPC request via POST and responds with JSON. It supports `initialize` for the 2025 clients and `server/discover` with the 2026-07-28 request headers and metadata. No persistent SSE channel or stdio launcher is needed. See the [transport](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) and [versioning rules](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning).

Use `list_tasks` with `scope=review`. Optionally filter by `reason` using `overdue`, `dueToday`, `followUp`, `delivery`, `dateHint`, `stale` or `duplicate`. Task responses can include `reason`, `daysWithoutUpdate`, `reviewedOn`, `suggestedDue`, `datePhrase`, `possibleDuplicateID`, `reviewWithID`, `repeatIDs`, `lastMentionID`, `lastMentionAt` and `lastMentionSeconds`. Use `update_task` with `reviewed=true` to log a review. Send `due` separately to confirm a date.

For organizer reviews, call `list_meetings` with `needsReview: true`, then `get_meeting`. The optional `organizer` object includes `projectMatches`, `automaticProjectID` when applicable, automatic and suggested note IDs, and `followUps` pointing to public task IDs with evidence. A possible delivery is a suggestion. Ask the user before completing it. The organizer's internal participant list and private task comments are excluded. Existing clients can ignore these additional fields.

Use the latest `revision` and `reviewRevision` from `get_meeting` with `review_meeting`. Choose `scan` to refresh suggestions, `keepProject` or `undoProject` for automatic filing, or `dismiss` to clear the review. Supply `noteID` for `link`, `unlink` or `skipNote`. Copy `taskID` and `taskRevision` from a pending follow-up for `keepOpen` or an explicitly requested `confirmDelivery`. Re-read after each decision. A stale revision yields HTTP 409.

## Examples

The client examples read `GRANIPA_WORKSPACE_TOKEN` from the client's environment. Have your secret manager supply it. Grañipa itself uses Keychain.

```sh
printf 'Authorization: Bearer %s\n' "$GRANIPA_WORKSPACE_TOKEN" |
  curl -fsS -H @- 'http://127.0.0.1:7799/v1/tasks?scope=waiting&limit=10'
```

With the Python MCP SDK 1.30.0, this read-only client lists the first ten pending follow-ups.

```python
import asyncio
import os
from mcp import ClientSession
from mcp.client.streamable_http import streamablehttp_client

async def main():
    headers = {"Authorization": "Bearer " + os.environ["GRANIPA_WORKSPACE_TOKEN"]}
    async with streamablehttp_client("http://127.0.0.1:7799/mcp", headers=headers) as (read, write, _):
        async with ClientSession(read, write) as session:
            await session.initialize()
            result = await session.call_tool("list_tasks", {"scope": "waiting", "limit": 10})
            if result.isError:
                raise RuntimeError(result.content)
            print(result.structuredContent)

asyncio.run(main())
```

To create a linked note, resolve the IDs with `list_projects` and `list_meetings`. Pass the resulting strings with `title`, `projectID` and `meetingIDs` to `create_note`. Use its returned `id` as `sourceID` on `create_task`. Review `get_project` and `list_tasks` to verify the result before continuing.
