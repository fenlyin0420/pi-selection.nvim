// Run pi-selection's /selection handler against the state file this Neovim session wrote.
// Usage: node test/consume.mts <cwd>   (PI_SELECTION_ENTRY overrides the extension path)
import process from "node:process";

const entry = process.env.PI_SELECTION_ENTRY ?? "/home/fenlyin/projects/pi-selection/index.ts";
const { default: ext } = await import(entry);

let handler: (args: string, ctx: unknown) => Promise<void> = async () => {};
ext({ registerCommand: (_name: string, options: { handler: typeof handler }) => {
  handler = options.handler;
} } as never);

const notes: string[] = [];
let inserted = "";
const ui = {
  notify: (message: string, level: string) => notes.push(`[${level}] ${message}`),
  getEditorText: () => "",
  setEditorText: (text: string) => { inserted = text; },
};

await handler("", { cwd: process.argv[2], ui });
console.log(notes.length ? notes.join("\n") : "(no warnings)");
console.log("---");
console.log(inserted.trimEnd());
