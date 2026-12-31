# pa3

Native macOS dictation and narration, with the PA3 Chrome extension for reading web pages aloud. PA3 runs Whisper and Qwen locally; the extension requests narration through a small native messaging bridge and plays the audio in Chrome.

Press `Space` to pause dictation or resume into a new paragraph. Press `o` to start a new paragraph, or `O` (Shift+O) to continue dictating at the end of the current, last paragraph without a paragraph break. While already dictating, `O` leaves dictation running unchanged.

Press `v` to paste into the current paragraph, using the selection while paused or the latest spoken text while dictating. Speech continues after the pasted text in the same paragraph; while paused, press Space to begin that continuation. Existing text after the insertion stays in place. Press `V` (Shift+V) to insert the clipboard as a separate paragraph after the current paragraph; subsequent speech starts another paragraph. Lowercase `v` uses the clipboard’s ending punctuation: text ending in `.`, `!`, `?`, `…`, `؟` (or their full-width equivalents), optionally followed by closing quotes/brackets, is pasted as a new sentence after the current sentence. Existing sentence punctuation is preserved, and a missing stop before the paste is supplied. Text without a sentence ending is an inline fragment, even if it contains several words; boundary punctuation immediately before it is removed, except ambiguous periods in abbreviations, initials, acronyms, and numbers. At a fragment join, the first word of resumed speech or the existing remainder loses its sentence-start capital. Local macOS linguistic tags preserve recognized names, and acronyms, mixed casing, and the pronoun “I” keep their casing; later sentences remain unchanged. Clipboard content keeps its punctuation and capitalization; whitespace is normalized. These are local boundary rules with no additional recognition request.

Use **Shortcuts** in the toolbar or press `?` to show or hide the complete, grouped keyboard reference. Opening it pauses dictation; closing it with `?`, Escape, or its close button resumes dictation if it was active before opening. If dictation was already paused, it stays paused. Scroll to see all commands, including editing and global shortcuts; commands stay listed even when unavailable in the current state. In a text editor, `?` remains ordinary text. Dictation detects the spoken language automatically for each audio clip; no language selection is needed, and transcription stays in the spoken language rather than translating to English.

Hebrew paragraphs display right to left using native bidirectional text layout. English phrases and numbers within Hebrew retain their normal order, and English paragraphs remain left to right. Whisper's detected language travels with each transcription and supplies the direction hint for text without strong letters, such as a paragraph containing only numbers. Arrow keys follow the displayed words; copying/pasting preserves the original logical text order.

While dictation is paused, press `t` to cycle the current word through lowercase → initial capital → uppercase → lowercase. Existing capitalization determines the next form; mixed casing resets to lowercase. Punctuation stays intact. `a` appends text after the selection; `i` or `I` inserts before it.

Deleting with `x` conservatively cleans up the deletion boundary: orphan commas, semicolons and colons at a paragraph start, separators newly adjacent to a sentence stop (such as `.,`), and newly doubled separators. A plain lowercase word exposed at a clear sentence or paragraph start receives an initial capital. Acronyms, mixed casing, dotted abbreviations, common abbreviations, and ambiguous boundaries are preserved. Existing ellipses and combinations such as `?!` are left alone.

Press `u` to undo the last transcript edit, restoring its text and selection. A deletion and its automatic cleanup undo together. Repeated presses step backward through up to 100 edits, including capitalization, insertion, replacement, repeat change, paragraph joins/splits, clipboard insertion, and completed spell checks. Undo history resets when a new session or dictation begins. In the text editor, `u` is ordinary text. Deletion cleanup runs only on deletion; clipboard paste has the boundary rules described above. Manual replacement/insertion and `t` preserve unusual punctuation and capitalization. Abbreviation detection is conservative but cannot identify every lowercase abbreviation; use `t` or manual editing to correct its choice.

After replacing `foo` with `bar`, `.` replaces the current selection with `bar`, while `>` replaces every remaining matching `foo` with `bar`. Matching is case-sensitive and uses whole tokens or selected phrases, preserving surrounding punctuation and paragraph boundaries. `.` does not change the original rule remembered for `>`. Bulk replacement is one undoable edit; replacement text is not recursively processed during the same command.

## Personal tasks

Press **Control+Option+Command+T** to open the task manager, or choose **Task manager…** from PA3's menu-bar menu. Its shortcut can be changed in **Settings…**. Opening dictation hides the task window; opening Tasks pauses and hides dictation. The separate task window has a project tree, a task list, and a description editor. Home and Work are the initial categories. Use the project pane's **+** menu to create a project; use **Subproject…** for a child of the selected project. Right-click a project to rename it or move its entire subtree. Click a category's disclosure triangle to collapse its projects. **New category…** adds a category; the gear menu also manages categories. **New task** creates a task in the selected project.

The task database is `pa3.sqlite` in the notes and tasks folder, which defaults to `~/.pa3`. Insert and Dictation keep edits in memory until returning to Normal. Switching tasks or closing the window finishes and saves the active edit first. Normal-mode edits save automatically; Command-S retries a save only in Normal mode. The footer distinguishes unsaved edits, local saves, and iCloud's reported upload status. Connections use rollback journaling and close after coordinated file access. PA3 checks for external changes every four seconds while the task window is open. Use one editing computer at a time and allow uploads to finish before switching computers; whole-file iCloud sync does not merge concurrent edits across devices.

The first line of a description is its subject, rendered in bold in the description and task list. The stored description remains plain text. PA3 reads due dates and priority from tags in the description.

```text
Arrange the kitchen repair
Call the contractor and confirm the parts list.
#due:2026-11-15 #priority:1
```

Use `#due:` with `YYYY-MM-DD`, `MM/DD/YYYY` (or `M/D/YYYY`), keywords (`today`, `tomorrow`), or relative formulas (`+1w`, `today+1w`, `tomorrow+2d`, `+2w3d`, `+1m`, using `d`/`w`/`m`). Keywords and formulas expand to a concrete `YYYY-MM-DD` date in the description when leaving Insert mode (or finishing Dictation). Use priorities 0 through 5, with 0 highest, via `#pri:`, `#prio:`, or `#priority:` followed by `N` or `pN` (for example `#pri:0`, `#prio:p1`, `#priority:P2`). Click the task-list circle or press `t` in the task list to toggle completion. PA3 stores completion separately from the description. Unknown tags and exact text formatting are preserved. Invalid dates and priorities are ignored. Completed tasks stay hidden unless **Show completed** is enabled, except that the selected task remains visible while editing.

The window starts with the project list active. Return or Right moves from projects to tasks, then to the selected description. Left moves from tasks back to projects. In the description, Left/Right moves the cursor; Escape from Normal mode returns to the task list. Up/Down and `j`/`k` navigate the active list. In the task list, `/` (or **Command-F**) opens a fuzzy search dialog scoped to the current project, ranking exact matches first, then all words in order, all words out of order, and partial word matches while filtering out non-matches; use Up/Down (or Control-N/P) to pick a match, Return to open its description, or Escape to clear. `n` creates a task pre-filled with `# ` while the task list is active, then focuses its Markdown description in Insert mode right after `# `. The task list displays the first line as the title with any leading Markdown `#` heading prefix removed. In the projects list, `n` opens a name prompt for a new top-level project in the selected project's category, or the first category if no project is selected. **Command-N** remains an alias for creating a task from the task list. Subproject and category creation use mouse controls. **Q** saves and closes only the task window from lists or Normal mode. In Dictation mode, **q**/**Q** discards the dictated text and returns to Normal without closing the window. In Insert mode and text fields, q/Q remains text. **Command-Q** and **Command-W** also close the task window. Reopening restores the active pane and selection, including after restarting PA3. The active pane has a highlighted heading.

The editor starts in Normal mode with Veda-style commands and Paper & Ink Markdown syntax highlighting (headings, nested/multi-line bold and italic, strikethrough, inline code, language-highlighted fenced code blocks for Swift/Go/C/C++/Rust/Python/JS/TS/Bash/JSON/YAML/SQL/Make, blockquotes, lists and checkboxes, horizontal rules, links/images, and tables; plus subtle highlighting for valid `#due:` and `#pri:` tags in Tasks). **Type** or `i` enters Insert mode; Escape returns to Normal and keeps the description focused. Escape from Normal returns to the task list. In Normal mode, Space is the leader key. Press `Space`, then `Space` to start dictation at the cursor or replace selected text. Control-Space and the microphone also start dictation. Press `Space`, `i`, `t` in Normal mode to insert the current local timestamp (`YYYY-MM-DD HH:mm:ss`) at the cursor or replace selected text. Escape cancels an unfinished leader command. To append to the end, use `G`, then `A`, then Control-Space. `G` and `$` put the Normal cursor on the last character; `A` moves after it in Insert mode before dictation begins. Dictation reuses PA3's controller, view, dictionary, and shortcuts. **Done** or Escape finishes dictation and returns to Normal with the description focused. Dictation commands edit only the passage in the current session, preserving the rest of the description. While paused, use arrows and Shift-arrows to select words, `c` to change words, `x` to delete selections, `J`/`S` to join or split paragraphs, and `u` to undo. `o` starts a new paragraph and `O` continues the current one. The session is one undoable edit, and the cursor remains at the end of the inserted passage when dictation finishes. Left/Right retains its text-editing behavior in Insert and Dictation modes. Reopening the window never starts the microphone. Press **?** from Normal mode or either list to toggle the grouped shortcut reference; Escape also closes it and restores the same pane. In Insert mode and text fields, **?** stays ordinary text. In Dictation mode, **?** opens PA3's shared dictation reference and pauses/resumes dictation as usual. The window-header help button also opens the reference.

In Tasks and Notes, press `v` to select characters or `V` to select whole lines. Both include the cursor. Shift with a plain arrow enters character selection from Normal or Insert. Use arrows, `h j k l`, word motions, `0`, `$`, `gg` or `G` to extend the selection. Vertical movement follows logical lines, even when text wraps. Press `o` to move the other end. Use `y` to copy, `d` or `x` to delete, `c` to replace by typing, `p` to paste over the selection or Space twice to dictate a replacement. Press Escape to return to Normal at the moving end.

- `f` followed by a character extends through the next match on the line. `t` stops just before it.
- `>>` and `<<` change indentation. For example, `V`, Down, `3>>` indents two lines by three levels.
- In Visual Line, Control or Option with Up/Down moves the selected block. Option-U/L changes case in either mode. Control-/ toggles line comments inside supported fenced code blocks.
- Delete and change commands copy text to the macOS clipboard. Paste uses the current clipboard contents.

Both Normal and Insert support Home/End for line boundaries, Control-Left/Right and Option-Left/Right for word navigation, Command-Left/Right for line boundaries, and Control-Home/End or Command-Up/Down for document boundaries. Control-Up/Down and Option-Up/Down move to paragraph boundaries; Page Up/Down moves by a page. Add Shift to those modified shortcuts to extend the native selection. Standard Cocoa Control-A/E, Control-B/F, Control-P/N, and Control-V navigation also works in both modes. Navigation stays in the editor pane.

Before writes, PA3 saves periodic SQLite snapshots in `~/Library/Application Support/PA3/task-backups`, retaining up to 16 snapshots per workspace and creating at most one per 15-minute interval. A stale save keeps the draft in the window and offers **Save draft as new task**. `make task-manager-test` checks storage, conflicts, metadata, document insertion, and modal editing without opening the microphone.

## Personal notes

Press **Control+Option+Command+N** to open the note manager, or choose **Note manager…** from PA3's menu-bar menu (configurable in **Settings…**). It shares the same three-pane layout, keyboard navigation, `/` fuzzy search, Veda-style modal editor, and embedded dictation as Tasks, without a database.

Notes are stored directly as plain UTF-8 markdown files (`YYYY-MM-DDTHH-MM-SS.md`, matching PKB's timestamp convention) inside the notes and tasks folder alongside `pa3.sqlite`. Top-level directories are sections (**Personal** and **Work** initially, plus any sections you add), nested subdirectories are projects and subprojects, and `.md` files inside projects are notes. The first line of each note is displayed as its title.

## Repository layout

- `Sources/`, `Native/`, and `Resources/`: the PA3 macOS app and native speech helper.
- `chrome-extension/`: the Chrome extension, Python native messaging bridge, and extension tests.
- `Tools/` and `Tests/`: app setup and validation tools.

The Chrome extension is a regular directory in this repository. Its original Git history is preserved; there is no submodule or separate checkout to update. App and extension changes can be reviewed and committed together while keeping their builds separate.

## Build and Run

```sh
brew install whisper.cpp
make app
open PA3.app
```

`brew install whisper.cpp` installs the native `whisper-server` and its llama.cpp dependency. PA3 finds Homebrew tools even when launched from Finder. `make app` builds and signs PA3 and its small native narrator helper, linked against Homebrew's public libllama/libmtmd APIs. The streaming helper uses the stateful audio API available in Homebrew llama.cpp 1.1.0. Validate library upgrades with `make decoder-test` and `make integration-test` before distributing a build. Rebuild PA3 after changes to the Homebrew libraries.

### Python for Qwen dictation

`make app` and `make restart` automatically select a compatible Python installed on this Mac. Run `make python-check` to check the interpreter alone. If none is available, the build asks for a path or waits while you install Python yourself (for example, `brew install python@3.14`). Press Return to search again or type `q` to cancel. Without a terminal, the check exits with setup instructions.

The Qwen helper uses standard Apple silicon CPython 3.12 through 3.15 with `venv` and `ensurepip`. The check searches PATH, Homebrew and Python.org installations. To select a specific interpreter, run `make qwen-setup PYTHON=/path/to/python3`. Each checkout remembers its selection under `.build` until `make clean`.

PA3.app includes only the Qwen worker script. `make qwen-setup` installs its dependencies into an isolated environment under `~/Library/Application Support/PA3/qwen-asr` that links to your installed Python. Both build targets run this setup. If you remove or replace that Python, run `make qwen-setup` again.

### Dictation model

In **Settings → General → Dictation model**, choose **Whisper** (default), **Qwen3-ASR 0.6B · 8-bit** or **Qwen3-ASR 1.7B · 8-bit**, then Save. Each Mac remembers its choice for the next dictation in PA3, Tasks and Notes. The first Qwen download includes the recognizer and word aligner (about 2.3 GB for 0.6B or 3.7 GB for 1.7B). Adding the other size reuses the aligner. Both recognizers stay on disk so you can switch back. Use Whisper for Hebrew. Narration and highlighting keep their own models.

Qwen receives new microphone frames through the MLX streaming API. It can revise recent text and reuse earlier audio features. PA3 retains provisional audio until it verifies a sentence and a pause. After a cut or a vocabulary edit it seeds a new stream with the remaining audio. The context duration is the earliest point a cut can happen. A long unfinished sentence can keep growing.

### Model installation

On launch, PA3 detects missing models and opens a download window with overall byte progress and each model’s status. It downloads Whisper large-v3-turbo, Qwen3-TTS 1.7B Base Q8_0 with its audio encoder/decoder, and PaddleOCR-VL 1.6 with its image encoder into `~/Library/Application Support/PA3/models`. Downloads are pinned to revisions and verified with SHA-256. Total model data is approximately 5.7 GB, including 1.8 GB for PaddleOCR under `models/paddleocr-vl`. Screen-rectangle narration uses PaddleOCR-VL through llama.cpp; Apple Vision supplies positions for highlighting. `make speech-setup` remains available for terminal speech-model setup and reuses a matching `models/whisper.ggml` from an existing checkout. Repeating terminal setup verifies existing files without downloading them again. `make clean` leaves installed models intact.

On another Mac, install the Homebrew prerequisite and run `make restart` from the checkout. If you copy an existing PA3.app, run `make qwen-setup` from the checkout on that Mac before using Qwen dictation. PA3 downloads any missing models automatically. The app bundle contains the selected voice reference and has no links back to this checkout. Open **Models…** from the menu bar to view progress. Cancel stops the current download; Retry keeps completed models and restarts the incomplete file. Downloads are verified before being installed, so failed transfers cannot replace a working model. Closing the progress window leaves the download running. Setup never opens the microphone. Start dictation after its model is ready; missing OCR files do not block installed speech models. Narration requests received before their models are installed return HTTP 503 and can be retried after setup; `GET /health` includes download status and progress. Set `PA3_MODEL_DIR` for a custom model directory in both setup and the app environment, or `PA3_WHISPER_MODEL` for a custom transcription model.

The app is signed with a local self-signed code-signing identity named `PA3 Local Code Signing Trusted`. `make app` creates and trusts that identity in your login keychain if it is missing. To skip the keychain identity and use ad-hoc signing for a one-off local build:

```sh
make SIGN_IDENTITY=- app
```

The app stays resident after paste. Use `Ctrl+Option+Command+P` to show it again, or use the menu-bar waveform icon.

To change the global shortcuts, right-click PA3's menu-bar icon and choose **Settings…**. Click a shortcut and press the new combination, then choose **Save**. Include Control, Option, or Command. Escape cancels recording; Cancel discards edits. **Restore shortcut defaults** fills in the original combinations for review before saving. PA3 remembers saved shortcuts across launches and reports duplicate or unavailable combinations. Opening settings pauses active dictation.

In the same dialog, use **Notes and tasks folder** to choose the shared storage directory. Clear the path to restore `~/.pa3`. Save and restart PA3 to use the new location. To open existing iCloud data, choose the original `iCloud Drive/PA3` folder.

## Testing

Run `make test` from this repository's root to check both PA3 and its Chrome extension. It requires the Homebrew speech tools, installed Qwen models, Node.js, and Python 3. The app checks include segmentation, HTTP framing, pronunciation, model-backed streaming decoder comparisons, model download integrity, interrupted transfers, cancellation, retry, and the missing-model microphone guard. The extension checks cover text extraction, highlighting, audio playback, and native bridge lifecycle.

| Command | Scope |
| --- | --- |
| `make test` | PA3 checks plus Chrome extension JavaScript and Python tests. |
| `make pa3-test` | PA3 checks only. |
| `make transcription-scheduling-test` | Deterministic live-preview scheduling regression; no model server or microphone needed. |
| `make extension-test` | Chrome extension JavaScript and Python tests only; no running app or models needed. |
| `make browser-test` | Audio, paragraph detection, and highlighting in isolated headless Chrome; requires Node.js 22+ and Chrome. Set `CHROME` for a custom executable. |
| `make integration-test` | Chrome extension bridge → running PA3 → real Qwen audio, including flow control and independent cancellation. Run with PA3 ready and idle; this does not play sound. |

See [Chrome extension setup](chrome-extension/README.md) to install the extension and register its native bridge. Browser and live-model integration checks are explicit targets because they need Chrome or a running PA3 instance.

For narration pause diagnostics, run `defaults write com.local.pa3 narrationCaptureEnabled -bool true` and `make restart`. No extension reload is needed. Streamed jobs retain their exact request (`request.json`), normalized generation plan (`plan.json`), continuous 24 kHz float PCM (`audio.wav`), and generation/publication/HTTP delivery events (`events.jsonl`) in `~/.cache/pa3/narration/<job-id>/` (or `$XDG_CACHE_HOME/pa3/narration/<job-id>/` when configured), alongside dictation recordings in `pa3/rec/`. Captures survive the extension's DELETE request and app restarts. The oldest captures are removed when retention exceeds 20 jobs or 128 MB. These local files contain the narrated text and audio. Disable future capture with `defaults write com.local.pa3 narrationCaptureEnabled -bool false` and restart PA3; existing captures remain until removed or aged out after re-enabling capture. Server delivery timestamps can identify late blocks but do not record Chrome's playback clock.

`make transcription-scheduling-test` supplies fixed recognition responses that disagree at a boundary. It measures publication order using simulated request time, without sleeping or running Whisper. It checks that validated live text is published before boundary verification, verification is bounded per round, and unchanged rejected boundaries are not retried.

`make replay-test` pushes spoken clips through the real transcription worker and checks that every cut lands in silence and that the words match the reference. Clips are built with the macOS `say` command by `make fixtures` and land in `Tests/fixtures`, together with `.txt` files holding the words spoken. The test needs the Homebrew speech tools and installed Whisper model. It uses recorded audio without opening the microphone.

Every dictation session is recorded in full to `~/.cache/pa3/rec` (or `$XDG_CACHE_HOME/pa3/rec`; set `PA3_RECORDING_DIR` to change it). To replay one:

```sh
PA3_INSTALL_DIR=$(pwd) .build/debug/pa3 --replay ~/.cache/pa3/rec/2026-09-06T10-00-00.wav --speed 4
```

For Qwen replay, run `make app` first and add `--engine qwen` for 0.6B or `--engine qwen-1.7b` for 1.7B. Add `--reference file.txt` to compare against known text. Without it, Whisper replay compares against a one-shot transcription of the whole clip when it is under 30 seconds. `--speed 1` paces the audio like a live session, which changes how much audio each Whisper round sees.

`--context-seconds N` sets the minimum window duration before sentence trimming becomes eligible (5–28 seconds; default 28). Unfinished sentences may extend beyond this threshold.

## Dictionaries

Open **Dictionaries…** from PA3’s menu-bar menu without starting dictation. The **Transcription** tab edits the local spelling hints for all three models. Whisper receives a comma-separated glossary and Qwen uses the same terms as stream context. These are hints, so recognition can still vary. The dictation toolbar’s Dictionary button and `D` open this tab. The **Narration** tab stores written-text → spoken-pronunciation entries shared by selected-text narration, HTTP narration, and the extension. Use **Add entry**, edit either field, **Preview** to listen without saving, and **Save** to persist changes. **Stop preview** stops narration. Transcription vocabulary and narration pronunciations are stored separately.

Narration matching ignores case, matches whole words or phrases, prefers longer phrases, and does not recursively substitute replacements. Dictionary substitutions run before filename, identifier, and comparison-symbol pronunciation. Request-specific `pronunciations` override saved entries with the same written text; previews do not alter the saved dictionary. Up to 100 entries are stored in `~/Library/Application Support/PA3/narration-dictionary.json`.

## Read selected text

Select text in another app and press **Ctrl+Option+Command+O**. PA3 reads it through macOS Accessibility and narrates it using VCTK p311. Press the same shortcut again to stop and cancel queued narration, including while speech is being generated or a selection is being read. The menu bar also has **Read selection / Stop**. The shortcut leaves focus in the source app and does not open the microphone or use the clipboard.

PA3 needs Accessibility permission in System Settings → Privacy & Security → Accessibility. Some apps do not expose selected text. In that case PA3 shows a brief notice instead of copying text or reading the whole document. Selection reads are bounded and limited to 100,000 characters. Stop dictation before using narration.

To read a screen rectangle, including in apps such as Kindle that do not expose selected text, press **Ctrl+Option+Command+R** or choose **Read screen rectangle / Stop** from the menu bar. Release the shortcut keys, drag a rectangle around the text, and release the mouse to narrate it. Press **Escape** to cancel the picker; either narration shortcut or **Stop narration** cancels pending recognition and stops speech. Stop dictation before starting screen narration. The selected-text shortcut remains separate: an unavailable selection shows a notice and never opens the rectangle picker.

On first use, allow PA3 in **System Settings → Privacy & Security → Screen Recording** (called **Screen & System Audio Recording** on newer macOS versions). Reopen PA3 if macOS requests it, then retry the shortcut. Screen text and formulas are recognized locally by PaddleOCR-VL through a private llama.cpp worker; the temporary screenshot is deleted after recognition. Apple Vision supplies position data for highlighting and preserves geometric heading and paragraph pauses. Greek letters, fractions, powers, logarithms, and square roots are converted to spoken wording. Unsupported formula notation shows a notice instead of reading raw LaTeX. Spoken formula phrases highlight the formula as a unit; ordinary prose retains word highlighting. The OCR worker unloads after one minute without a recognition request. During playback, a click-through warm-gray background marks the current sentence and a darker shade follows the spoken word, using the Chrome extension palette. Highlight boxes sit two screen points higher. PA3 temporarily hides the overlay on scrolling or other input, then rechecks the visible portion of the source window with local OCR. It restores highlighting only where a unique sequence of surrounding words identifies the passage. Offscreen, covered, ambiguous, or very short passages remain unhighlighted while narration continues. Window movement and resizing trigger fresh geometry; no wheel-distance estimate is used. Only the current in-memory screen image is retained while the narration is active. Word timing uses the local Whisper model and can add a short delay before speech begins. If timing is unavailable or uncertain, PA3 highlights the current passage and continues reading. Select one column at a time for predictable reading order. Small, blurry, or protected screen content may not be readable. No text found, permission failures, and capture failures show a notice instead of starting speech.

Narration plays in the background without a reader window or changing the original app's selection. If the speech model returns silence, PA3 retries once. A failed selection narration shows a brief notice.

## Local narration

Right-click PA3’s menu-bar icon, open **Settings…**, and type a **Narration speed** from 0.5 to 2 or use the arrows to adjust it by 0.1×. Leave the field blank to restore the 1.05× default. Click **Save**. Playback preserves pitch. Changes apply when the next sentence starts, including during an ongoing reading. Chrome has its own speed setting. Exported audio and streams stay at the generated speed.

Narration skips parenthesized single file/path references with a colon and line number, such as `(src/file.swift:42)`. Line ranges and optional columns also qualify. PA3 also skips complete parenthetical groups containing an `http://`, `https://`, or `www.` link, including Markdown links such as `(see [docs](https://example.org))`. This applies to selected terminal text and API narration. Ordinary parenthetical explanations, nested prose without links, and unmatched parentheses remain spoken. Source text and highlighting positions are unchanged.

Narration reads filenames and paths explicitly, including underscores, `:line:column` references, and line ranges such as `file.c:100-200` ("file dot C, lines 100 to 200"). Standalone identifiers such as `type_name_t` read as "type underscore name underscore tee", with single-letter parts pronounced by their letter names. See the [supported file extensions and pronunciation rules](FileExtensions.md).

PA3 accepts narration requests on `127.0.0.1:65462` while it is running, including when its window is hidden. Its default narrator is **VCTK p311, an American male speaker from Iowa**, identified as `vctk-p311`. Native llama.cpp runs Qwen3-TTS 1.7B Base Q8_0 on the Apple Silicon GPU, using the selected recording as its voice reference. The reference is used at its natural pitch and speed. The recording is from the CSTR VCTK Corpus, by Junichi Yamagishi, Christophe Veaux, and Kirsten MacDonald (University of Edinburgh), licensed under CC BY 4.0. Source details and license are bundled in `Resources/Voices/`.

PA3 installs missing models automatically with a progress window. `make tts-setup` remains an alias for the same setup. The selected recording and provenance are in `Resources/Voices` and copied into the app. Narration runs offline after setup.

PA3 preloads Qwen in a persistent native helper once models are installed and keeps the weights on the GPU between requests. It prepares up to three pieces ahead of playback. Chrome, selected text, and OCR use the same PA3 text preparation and sentence planner. Each sentence is one Qwen request, including long sentences; character budgets and delivery modes do not introduce extra cuts. Local playback waits for the sentence WAV, while browser streaming publishes audio during generation. The screen recognition and preparation notice stays visible until audio playback starts; stopping or failing the request clears that pending notice. Generation can fall behind on a busy GPU. Excess silence at piece edges is trimmed, targeting 200 ms between sentences, 400 ms between list items, and 650 ms between paragraphs and before/after lists. A colon introducing a list gets the full list-boundary pause. Numeric labels stay with their sentence; bullet symbols are not spoken. Blank lines and Unicode paragraph separators mark paragraphs. A new unindented line after a complete sentence also starts a paragraph, while unfinished lines can wrap. For ambiguous unpunctuated lists, use a blank line after the list. Interior pauses are preserved. The generated voice can differ from the reference recording.

Send text with curl:

```sh
TOKEN=$(cat "$HOME/Library/Application Support/PA3/narration-token")
curl -s http://127.0.0.1:65462/v1/narrations \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"text":"PA3 is ready to narrate.","pronunciations":{"PA3":"P A three"}}'
```

The response is HTTP 202 with a job `id` and its current `state`. Accepted jobs continue if curl disconnects. Short pieces play in sequence while PA3 generates upcoming pieces. Cancelling an in-flight generation stops its worker; PA3 reloads it in the background when dictation is idle.

| Request | Result |
| --- | --- |
| `GET /health` | Configuration, runtime readiness, dictation status, and queue depth. `model_loaded` becomes true after preloading. No token required. |
| `POST /v1/narrations` | Queue text for playback. |
| `GET /v1/narrations/ID` | Job state, number of pieces generated/played, and audio availability. |
| `GET /v1/narrations/ID/audio` | Download WAV for a completed audio-only job. |
| `DELETE /v1/narrations/ID` | Cancel a queued or active job. |
| `POST /v1/narrations/stop` with `{}` | Stop playback and cancel all queued jobs. |

All job endpoints require the bearer token. POST requests require JSON and a Content-Length, as curl supplies above. Browser cross-origin requests, chunked request bodies, and HTTP pipelining are rejected. The listener binds only to IPv4 loopback. Set `PA3_NARRATION_PORT` in the app process environment to change its port.

Optional JSON fields are `voice`, `language`, `instruct`, `mode`, and `pronunciations`. Defaults are `vctk-p311`, `English`, and `enqueue`. Omitting `voice` uses p311; `"voice":"p311"` and `"voice":"vctk-p311"` select it explicitly. Use `mode: "replace"` to cancel existing narration before speaking the new text. The default inherits its delivery from the saved reference recording. Nonempty `instruct` returns 422 because this native runtime has no delivery-instruction option. `pronunciations` maps literal written words or phrases to spoken spellings; matches are case-insensitive and do not replace parts of larger words. Longer matching phrases win, and substitutions do not run recursively.

The previous named preset voices and `Auto` language are no longer supported and return 422. Languages are English, Russian, Chinese, Japanese, Korean, German, French, Portuguese, Spanish, and Italian. Hebrew is unsupported. Voice and language names are case-insensitive.

The extension can request `"output":"audio"` to generate a WAV without PA3 playing it. This mode accepts up to 4,000 characters per request. Poll the job until `completed`, then fetch `/v1/narrations/ID/audio` with the same bearer token. The response is `audio/wav`; DELETE the job after downloading to release the file. Audio expires after five minutes, and exports are limited to 32 MiB per job and 128 MiB of retained/generated audio. `pieces_generated` reports generation progress; `pieces_played` stays zero for audio-only jobs. The default `"output":"playback"` keeps normal PA3 playback. Audio-only completion means generation finished, not that a client has played the audio.

For paragraph narration with source timings, send `"output":"stream","timing":"words"`. PA3 uses the same complete-sentence requests as local playback and audio export. Streaming tops up the final silence to the planned pause, normally 200 ms at sentence boundaries, while preserving longer natural pauses and every generated speech sample. A private Whisper worker recognizes overlapping audio windows locally; each published PCM block includes `word_timings` with `start`/`end` in seconds from the start of the job and `location`/`length` in UTF-16 units of the original request. Dictionary and pronunciation expansions keep their original source ranges. Chunks wait for recognition before publication. Timings are estimates, and unmatched words may have no individual timing. If alignment is uncertain, audio continues with no new timings and highlighting holds its last reliable position until recognition recovers. Cold model loading and recognition add startup latency. Plain streaming requests without `timing` also retain sentence generation.

The opt-in `--narration-timing-live-test` runs sentence generation and recognition in a separate process without an HTTP listener or playback. From the checkout, use `PA3_INSTALL_DIR="$PWD/PA3.app/Contents/Resources" .build/debug/pa3 --narration-timing-live-test` after building. Set `PA3_NARRATION_TIMING_TEXT` to check a specific paragraph. It requires installed Qwen and Whisper models.

The extension's Chrome native messaging bridge uses this API and keeps the token outside the browser. Chrome handles playback, pause, navigation, and speed. The bridge requires only Python 3's standard library; Qwen runs exclusively in PA3. Follow [Chrome extension setup](chrome-extension/README.md) to install it. The [bridge documentation](chrome-extension/native/README.md) describes streaming and playback flow control.

Jobs can be queued, loading, generating, playing, completed, cancelled, or failed. Completion means playback finished. Generation can overlap playback. History keeps the latest 100 jobs in memory; restarting clears it. The queue holds ten waiting jobs, plus one active job. Requests allow 100,000 text characters and 512 KB of JSON. Queue overflow returns 429; invalid fields return 422; missing runtime files return 503.

Starting dictation cancels narration. While dictation is active or its audio output is being restored, new narration requests return 409. PA3 preserves the user's system mute and volume settings. Press **Ctrl+Option+Command+O** again, use the menu bar's **Stop narration** item, or use the stop endpoint to interrupt speech.

`make test` includes HTTP framing, Unicode splitting, and pronunciation tests. To exercise the running app with queue, playback, and cancellation tests, run `make narration-test`. This plays short test phrases and cancels outstanding narration jobs.

## Dictation controls

- `Enter`: paste current transcript into the previously active app and hide PA3.
- `q`, `Esc`, `Ctrl+C`: discard and hide PA3.
- `Space`: pause/resume dictation.
- `Context`: minimum window duration before trimming is eligible (5–28 seconds; default 28). This is a lower threshold, not an input ceiling: an unfinished sentence may continue through 60–70 seconds or longer. PA3 trims only completed sentences at acoustic pauses, checking the retained opening and committed head. Live text is published before those checks. Each round attempts at most one sentence boundary with two verification requests; a disagreement preserves provisional text and audio, and an unchanged rejected head is skipped until the wording or available sentence boundaries change. Each ordinary update makes one dictionary-guided recognition request. The prompt contains only the comma-separated glossary ending in a period, without a heading or invented punctuation example; the old combination caused glossary-prefix hallucinations in saved recordings. Startup retains one second of pre-roll and requires sustained speech activity; silence does not trigger repeated transcription. Full session recordings retain the original timeline.
- The audio capture callback feeds a bounded queue while a separate worker drains accumulated audio and feeds the selected local recognizer.
- macOS may prompt for Microphone and Accessibility permissions. Accessibility is needed for paste automation through System Events.

For immediate client playback, use `"output":"pieces"`. Job status includes `audio_pieces`, an ordered array of ready pieces with `start`/`end` fractions of the submitted text (UTF-16 positions, for approximate highlighting). Fetch each `/v1/narrations/ID/audio/INDEX` as soon as it appears, including while the job is `generating`. Each response is a standalone WAV. `pieces` gives the total count; apply sentence pauses only after the last piece. This mode has the same authentication, limits, deletion, and five-minute retention as audio export. This mode remains available for clients that need standalone WAV pieces.

The `pieces` mode returns the same complete sentences used by every other delivery mode. Commas and character counts do not create extra model requests. Startup can take longer for long sentences; the Qwen helper retains its existing 81.92-second generation limit per request.

For true incremental audio, use `"output":"stream"`. PA3 passes each whole sentence to Qwen and decodes audio during generation without resetting sentence context. Poll `audio_chunks` in job status; each entry has `samples` and `sample_rate`. Download new entries from `/v1/narrations/ID/chunks/INDEX` as `application/octet-stream`: mono little-endian float32 PCM at 24 kHz. Blocks are contiguous and immutable, with only initial silence trimmed. Completion marks the end of the audio stream; clients must consume every published block before finishing playback and then DELETE the job. Streams accept up to 100,000 text characters so clients can submit the complete source without splitting sentences or paragraphs. The export audio-size limits and five-minute retention still apply. The extension uses this mode and schedules blocks with Web Audio; the `pieces` mode remains available to API clients that need sentence WAVs.

The llama.cpp 1.1.0 Qwen streaming helper produces audio in 72-frame windows (about 5.76 seconds of audio). PA3 publishes audio as the helper produces it and explicitly flushes the remainder at sentence end. Calling the decoder on shorter intermediate blocks corrupts subsequent audio because its state includes padding. This limits safe startup latency on the current backend. `make test` includes publication boundaries and model-backed waveform comparisons against full-window decoding with identical codec frames. `make decoder-test` runs just these compatibility checks. Both need the models installed by PA3 or `make speech-setup`; use `PA3_MODEL_DIR=/path/to/models` for a custom location. The fixture also reproduces the old short-window corruption, so a passing comparison alone cannot hide a broken test.

The opt-in `PA3.app/Contents/MacOS/pa3 --screen-highlight-live-check` opens a self-contained scroll fixture without starting speech or loading models. Use its controls to move the passage, scroll it out of view, and restore it. The check requires existing Screen Recording permission and exits with a result when **Finish check** is pressed. `--screen-text-test` also covers relocation, repeated passages, stale OCR results, source glyph preservation, light/dark colors, and vertical alignment.

The opt-in `PA3.app/Contents/MacOS/pa3 --screen-ocr-test /path/to/capture.png` checks the installed PaddleOCR model, formula speech conversion, visual word mapping, cancellation, and worker recovery. It requires the screen models and llama-server; ordinary `--screen-text-test` checks formula parsing and capture lifecycle without loading the model.
