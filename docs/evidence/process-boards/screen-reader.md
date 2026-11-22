# Leitura do quadro com Orca

Uma sessão de Chromium com janela, Orca 46.1 e o sintetizador eSpeak NG percorreu o quadro de aprovação com 32 casos fictícios. O registro contém as frases que o Orca enviou para fala. O navegador usou a localidade pt-BR e o Orca manteve seus nomes de controles em inglês. Um segundo navegador, isolado da sessão de acessibilidade, alterou um caso ao mesmo tempo.

| Interação | Resultado observado |
| --- | --- |
| Entrada no quadro | O leitor apresentou o título e o resumo do documento. Nenhum contador de coluna foi anunciado automaticamente. Antes do ajuste, a entrada também lia contadores das colunas, inclusive três repetições de “Final · 0 exibidos de 0 correspondentes”. |
| Foco no seletor de etapa | “Ir para etapa combo box.” e “Todas as etapas.” |
| Foco no cabeçalho de Rascunho | O Orca leu o nome e o nível do cabeçalho, depois a posição da janela de cartões, “Inicial · 10 exibidos de 30 correspondentes.” |
| Outra pessoa move o caso em foco | O link do mesmo caso manteve o foco em Em análise. O leitor apresentou o novo contexto do link e um único aviso com as duas contagens, “Rascunho · 29 casos. Em análise · 3 casos”. |
| Queda de conexão depois de confirmar outro caso | “Sem conexão · ações indisponíveis”, uma vez. |
| Reconexão enquanto o comprovante aguarda resposta | “Conferindo alterações…”, uma vez. Após a liberação da resposta, “Ao vivo” e “A ação foi confirmada. O quadro está atualizado.” |
| Atualizações sem mudanças | Três reconciliações antes da alteração e três depois da recuperação produziram zero frases. |

O teste coletou as linhas de fala do próprio Orca no Linux com AT-SPI, Speech Dispatcher e saída de áudio nula. O Chromium usado foi o Google Chrome for Testing 156.0.8078.4, em uma área de trabalho privada de 1440 × 900. A inteligibilidade do áudio em um dispositivo físico e a experiência de um participante usando seu próprio leitor continuam pendentes. [Transcrição após o login](release/screen-reader.json)

## Reproduzir

1. Prepare um banco PostgreSQL de testes descartável, migre-o e compile os assets do projeto. Escolha um sufixo exclusivo para `MIX_TEST_PARTITION` começando por `_input_`. O cenário altera dois casos fictícios por execução.
2. Em um terminal, configure `MIX_ENV=test`, `FLOW_BOARD_SCENARIO=performance`, `FLOW_PROBE_PORT=0` e `FLOW_CAPTURE_DIR` para um diretório temporário. Execute `mix run --no-start scripts/rehearse_process_board.exs` e aguarde `UX_FIXTURE_READY`.
3. Na mesma sessão gráfica isolada do navegador, inicie Speech Dispatcher e Orca com fala habilitada e `--debug-file` apontando para um arquivo temporário privado. O log completo pode conter dados de formulários.
4. Configure `ORCA_DEBUG_LOG` com esse caminho. `PLAYWRIGHT_MODULE` e `CHROMIUM_EXECUTABLE` podem indicar instalações locais. Execute `node test/browser/process_board_screen_reader.cjs "$FLOW_CAPTURE_DIR" "$FLOW_CAPTURE_DIR/transcript.json"`. A saída JSON começa após a autenticação.
5. Encerre o servidor de teste e a sessão gráfica quando o roteiro terminar. [Roteiro do teste](../../../test/browser/process_board_screen_reader.cjs)
