# Reading the process board with Orca

Orca 46.1 and the eSpeak NG synthesizer read the approval board with 32 fictional cases in a Chromium window. The transcript records the phrases Orca sent to speech. Chromium used the pt-BR locale and Orca used English control names. A second browser, isolated from the accessibility session, updated a case while the first was open.

| Interaction | Observed result |
| --- | --- |
| Open the board | Orca read the title and document summary. The column counts stayed silent. Before the change, Orca also read the counts, including “Final · 0 exibidos de 0 correspondentes” three times. |
| Focus the stage picker | “Ir para etapa combo box.” followed by “Todas as etapas.” |
| Focus the Rascunho heading | Orca read the heading name and level, then the number of matching cards on the page, “Inicial · 10 exibidos de 30 correspondentes.” |
| Another user moves the focused case | Focus stayed on the same case link in **Em análise**. Orca read the link’s new context and announced both changed counts once, “Rascunho · 29 casos. Em análise · 3 casos”. |
| Lose the connection after confirming another case | “Sem conexão · ações indisponíveis”, once. |
| Reconnect while waiting for the command receipt | “Conferindo alterações…”, once. When the response arrived, Orca read “Ao vivo” and “A ação foi confirmada. O quadro está atualizado.” |
| Refresh with no changes | Three reconciliations before the change and three after recovery produced no speech. |

The test captured Orca’s speech output on Linux with AT-SPI, Speech Dispatcher and a null audio output. It ran Google Chrome for Testing 156.0.8078.4 on a private 1440 × 900 desktop. Audio intelligibility on a physical device and a participant’s experience with their own screen reader still need evaluation. [Post-login transcript](release/screen-reader.json)

## Reproduce the check

1. Prepare and migrate a disposable PostgreSQL test database, then build the project assets. Choose a unique `MIX_TEST_PARTITION` suffix beginning with `_input_`. Each run changes two fictional cases.
2. Set `MIX_ENV=test`, `FLOW_BOARD_SCENARIO=performance` and `FLOW_PROBE_PORT=0`. Point `FLOW_CAPTURE_DIR` to a temporary directory. Run `mix run --no-start scripts/rehearse_process_board.exs` and wait for `UX_FIXTURE_READY`.
3. Start Speech Dispatcher and Orca with speech enabled in the browser’s isolated graphical session. Point Orca’s `--debug-file` at a private temporary file. The full log can contain form data.
4. Set `ORCA_DEBUG_LOG` to that path. Use `PLAYWRIGHT_MODULE` and `CHROMIUM_EXECUTABLE` to select local installations if needed. Run `node test/browser/process_board_screen_reader.cjs "$FLOW_CAPTURE_DIR" "$FLOW_CAPTURE_DIR/transcript.json"`. The JSON transcript starts after sign-in.
5. Stop the test server and graphical session when the rehearsal finishes. [Browser driver](../../../test/browser/process_board_screen_reader.cjs)
