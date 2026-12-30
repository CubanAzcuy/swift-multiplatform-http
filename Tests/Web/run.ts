// What `PlatformHttp` does with redirects in a headless Chrome, against servers on 127.0.0.1. All values are made up.
//
//   COMPOSE_PLATFORM=web swift package --swift-sdk <a wasm SDK> js --product WebRedirectPage --output SITE
//   SWIFT_MULTIPLATFORM_LOCAL=… deno run -A --unstable-no-legacy-abort Tests/Web/run.ts --site SITE
//
// The driver for Chrome is the web UI package's.
const local = Deno.env.get("SWIFT_MULTIPLATFORM_LOCAL");
const at = Deno.args.indexOf("--site");
if (!local || at < 0) {
  console.error("SWIFT_MULTIPLATFORM_LOCAL=… deno run -A Tests/Web/run.ts --site FOLDER");
  Deno.exit(2);
}
const site = await Deno.realPath(Deno.args[at + 1]);
const { Chrome } = await import(`file://${local}/swift-multiplatform-web/BrowserTests/lib/chrome.ts`);
const { serve } = await import(`file://${local}/swift-multiplatform-web/BrowserTests/lib/server.ts`);
// The page's own files: the WASI shim the wasm runs on, from the web UI package, and a page that starts it.
const shim = `${local}/swift-multiplatform-web/page/wasi-shim`;
await Deno.mkdir(`${site}/wasi-shim`, { recursive: true });
for await (const file of Deno.readDir(shim)) if (file.isFile) await Deno.copyFile(`${shim}/${file.name}`, `${site}/wasi-shim/${file.name}`);
await Deno.writeTextFile(`${site}/index.html`, `<!doctype html>
<script type="importmap">{ "imports": { "@bjorn3/browser_wasi_shim": "./wasi-shim/index.js" } }</script>
<script type="module">import { init } from "./index.js"; await init();</script>`);

function preflight(request: Request): Response {
  return new Response(null, { status: 204, headers: {
    "access-control-allow-origin": "*",
    "access-control-allow-headers": request.headers.get("access-control-request-headers") ?? "",
    "access-control-allow-methods": "GET",
  } });
}
function start(answer: (request: Request, url: URL) => Response) {
  return Deno.serve({ hostname: "127.0.0.1", port: 0, onListen: () => {} }, (request: Request) => answer(request, new URL(request.url)));
}

// The other server: whatever reaches it at all is counted.
const reached: string[] = [];
const other = start((request) => {
  reached.push(request.method);
  return request.method === "OPTIONS" ? preflight(request) : new Response("moved here", { headers: { "access-control-allow-origin": "*" } });
});
const target = `http://127.0.0.1:${other.addr.port}/there`;
// The first server. /allowed redirects as a server that lets pages call it, /bare without saying so, /all redirects the preflight too.
const first = start((request, url) => {
  if (request.method === "OPTIONS" && url.pathname !== "/all") return preflight(request);
  const headers: Record<string, string> = { location: target };
  if (url.pathname === "/allowed") headers["access-control-allow-origin"] = "*";
  return new Response(null, { status: Number(url.searchParams.get("status") ?? 302), headers });
});
const server = `http://127.0.0.1:${first.addr.port}`;

let checks = 0, failures = 0;
function check(name: string, passed: boolean, detail = "") {
  checks += 1;
  if (!passed) failures += 1;
  console.log(`${passed ? "ok  " : "FAIL"} ${name}${passed ? "" : `: ${detail}`}`);
}

const files = serve({ app: site });
const chrome = await Chrome.launch();
try {
  const page = await chrome.page();
  await page.goto(`${files.url}app/index.html`);
  await page.waitFor("window.ask", "the page", 60000);
  let number = 0;
  async function ask(url: string, header = "", listed = ""): Promise<{ answer: string; reached: number }> {
    const mine = ++number, before = reached.length;
    await page.eval(`window.ask(${mine}, ${JSON.stringify(url)}, ${JSON.stringify(header)}, ${JSON.stringify(listed)})`);
    await page.waitFor(`window.answers[${mine}]`, "the answer", 30000);
    return { answer: await page.eval(`window.answers[${mine}]`), reached: reached.length - before };
  }

  for (const header of ["aUtHoRiZaTiOn", "cOoKiE", "pRoXy-AuThOrIzAtIoN", "x-pLeX-tOkEn", "X-eMbY-tOkEn", "x-EMBY-authorization",
                        "x-mediaBROWSER-token", "x-API-key", "aPi-KeY"]) {
    for (const status of [302, 307]) {
      const got = await ask(`${server}/allowed?status=${status}`, header);
      check(`${header}, ${status}: not followed`, got.answer === "redirects" && got.reached === 0, JSON.stringify(got));
    }
  }
  const own = await ask(`${server}/allowed`, "x-MY-login", "X-My-Login");
  check("a name the app lists, in another case: not followed", own.answer === "redirects" && own.reached === 0, JSON.stringify(own));
  const plain = await ask(`${server}/allowed`);
  check("without a login the redirect is followed", plain.answer === "200 moved here" && plain.reached === 1, JSON.stringify(plain));
  const harmless = await ask(`${server}/allowed`, "X-Other");
  check("a header that is no login is followed", harmless.answer === "200 moved here" && harmless.reached >= 1, JSON.stringify(harmless));

  // What a page can't see: recorded, so that a change in the browser shows.
  for (const [name, path, header] of [["a redirect that doesn't allow pages", "/bare", ""], ["the same with a login", "/bare", "X-Plex-Token"],
                                      ["a redirected preflight", "/all", "Authorization"]]) {
    const got = await ask(`${server}${path}?api_key=made-up-key`, header);
    check(`${name}: an error without the query, the other server not reached (${got.answer.slice(0, 40)}…)`,
          !got.answer.startsWith("200") && !got.answer.includes("made-up-key") && got.reached === 0, JSON.stringify(got));
  }
  const gone = await ask("http://127.0.0.1:1/a?api_key=made-up-key");
  check("unreachable: the error names no query", gone.answer.includes("reach http://127.0.0.1:1") && !gone.answer.includes("made-up-key"), gone.answer);
} finally {
  await chrome.close();
  await files.close();
  await first.shutdown();
  await other.shutdown();
}
console.log(`${checks} checks, ${failures} failed`);
Deno.exit(failures === 0 ? 0 : 1);
