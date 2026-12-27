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
