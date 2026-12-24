import { readFile, realpath, stat } from "node:fs/promises";
import { createServer } from "node:http";
import { extname, isAbsolute, relative, resolve, sep } from "node:path";

const ContentTypes = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".css": "text/css",
  ".json": "application/json",
  ".png": "image/png",
  ".svg": "image/svg+xml",
  ".ico": "image/x-icon",
};

/**
 * ディレクトリの中の実ファイルだけを loopback の空きポートで配信し、使い終えたら閉じる。
 *
 * @param root 配信するディレクトリ
 * @param useFiles 配信の origin（`http://127.0.0.1:<port>`）を受け取る処理
 * @returns `useFiles` の戻り値
 * @throws `root` が無い・解決できない、loopback のポートで待ち受けられないとき
 */
export async function withStaticFiles(root, useFiles) {
  const serveStatic = async () => {
    const rootPath = await realpath(root);
    const server = createServer(async (request, response) => {
      try {
        const { pathname } = new URL(request.url ?? "/", "http://127.0.0.1");
        const decoded = decodeURIComponent(pathname);
        const target = await realpath(resolve(rootPath, decoded === "/" ? "index.html" : `.${decoded}`));
        const fromRoot = relative(rootPath, target);
        // ディレクトリ名の共通接頭辞や、外へ向くシンボリックリンクは配信の境界にしない。
        const escapesRoot = fromRoot === ".." || fromRoot.startsWith(`..${sep}`) || isAbsolute(fromRoot);
        const isServedAsset = !escapesRoot && (await stat(target)).isFile();
        if (!isServedAsset) {
          response.writeHead(404).end("not found");
          return;
        }
        const contents = await readFile(target);
        response.writeHead(200, { "content-type": ContentTypes[extname(target)] ?? "application/octet-stream" }).end(contents);
      } catch (error) {
        const hasNoMatchingAsset = error instanceof URIError || error.code === "ENOENT" || error.code === "ENOTDIR";
        if (hasNoMatchingAsset) {
          response.writeHead(404).end("not found");
          return;
        }
        response.writeHead(500).end("Could not read static file");
      }
    });
    await new Promise((resolveListen, reject) => {
      server.once("error", reject);
      server.listen(0, "127.0.0.1", () => {
        server.off("error", reject);
        resolveListen();
      });
    });
    const { port } = server.address();
    return { server, origin: `http://127.0.0.1:${port}` };
  };
  const { server, origin } = await serveStatic();
  try {
    return await useFiles(origin);
  } finally {
    const closed = new Promise((resolveClose) => server.close(resolveClose));
    server.closeAllConnections();
    await closed;
  }
}
