// apps/client/lib/mcp/mcp_activity.dart: McpActivity.rainbow / tintAt.
export const mcpEchoColors = [
  '#ff7e77', '#fd8358', '#f68c36', '#ea9602', '#d6a200', '#c2ac00',
  '#a8b61f', '#89be47', '#61c568', '#23c987', '#00c7a6', '#00c4bd',
  '#00c1d0', '#00bee5', '#00b8ff', '#60b0ff', '#81a8ff', '#9aa0ff',
  '#b296ff', '#ca8cf5', '#dd84e2', '#ec7fca', '#f77cb0', '#fe7b94',
] as const;

export function mountTerminalReplay(terminal: HTMLElement) {
  const cells = [...terminal.querySelectorAll<HTMLElement>('[data-mcp-echo-cell]')];
  const rows = [...terminal.querySelectorAll<HTMLElement>('[data-mcp-output-row]')];
  const inputCaret = terminal.querySelector<HTMLElement>('[data-mcp-input-caret]')!;
  const outputCaret = terminal.querySelector<HTMLElement>('[data-mcp-output-caret]')!;
  const prompt = terminal.querySelector<HTMLElement>('[data-mcp-next-prompt]')!;
  let shownCells = -1;
  let shownRows = -1;
  let submitted: boolean | undefined;

  function render(echo: number, output: number, running: boolean) {
    if (shownCells !== echo) {
      cells.forEach((cell, index) => { cell.hidden = index >= echo; });
      shownCells = echo;
    }
    if (shownRows !== output || submitted !== running) {
      rows.forEach((row, index) => { row.hidden = index >= output; });
      inputCaret.hidden = running;
      outputCaret.hidden = !running || output === rows.length;
      prompt.hidden = output !== rows.length;
      shownRows = output;
      submitted = running;
    }
  }

  return { cells: cells.length, rows: rows.length, render, reset: () => render(cells.length, rows.length, true) };
}
