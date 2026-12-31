'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { createRequire } = require('node:module');
const { pathToFileURL } = require('node:url');

/**
 * 使える最初の `typescript` を読み込み、6 系までのコンパイラ API の形で返す。
 *
 * フック `block-code-style-violation.sh` の検出器と push 前の検査 `added-code-style-violations.sh` が共有する。
 *
 * 候補は、`directories` のそれぞれから node が探すフォルダ(上位の `node_modules` と `NODE_PATH` の各項目)を順に並べ、
 * 最後に `directories` を渡した `require.resolve` の答えを足したもの(Yarn PnP は `node_modules` を作らず、`require.resolve` だけが場所を知っている)。
 *
 * @param directories 探し始めるフォルダ。先のものを優先する
 * @returns 使える候補が無ければ undefined(API を持たない 7.0 系と、API を読めない・動かせない 7.1 系は使えない候補。入口のファイルが欠けた `typescript` は
 *          候補に数えない)
 * @throws 使える候補が無く、`typescript` 自体の読み込みが例外を投げた候補があるとき、そのうちの 1 つ
 */
async function loadTypeScript(directories) {
  const loadErrors = [];
  const candidates = [...directories.flatMap(mainsVisibleFrom), mainResolvedByNode()].filter(Boolean);
  for (const main of new Set(candidates)) {
    const typescript = await usableTypeScript(main);
    if (typescript !== undefined) return typescript;
  }
  if (loadErrors.length > 0) throw loadErrors[0];
  return undefined;

  function mainsVisibleFrom(directory) {
    const folders = createRequire(path.resolve(directory, 'noop.js')).resolve.paths('typescript');
    return folders.map(folder => path.join(folder, 'typescript')).filter(root => fs.existsSync(root)).map(mainOf);
  }

  /** @returns パッケージの入口。`main` の無い 7 系は、自分の名前で `exports` から引く。見つからなければ undefined */
  function mainOf(root) {
    const own = createRequire(path.join(root, 'package.json'));
    return resolved(() => own.resolve(root)) ?? resolved(() => own.resolve('typescript'));
  }

  function mainResolvedByNode() {
    return resolved(() => require.resolve('typescript', { paths: directories }));
  }

  /** @returns `resolve` の答え。見つからなければ undefined */
  function resolved(resolve) {
    try {
      return resolve();
    } catch {
      return undefined;
    }
  }

  async function usableTypeScript(main) {
    let loaded;
    try {
      loaded = require(main);
    } catch (error) {
      loadErrors.push(error);
      return undefined;
    }
    if (typeof loaded?.createSourceFile === 'function') return loaded;
    try {
      return await nativeTypeScript(createRequire(main));
    } catch {
      return undefined;
    }
  }

  /**
   * 7.1 系の API を、6 系までの形(`createSourceFile` と `forEachChild`)に合わせる。`createSourceFile` の引数のうち、対象の版と親の設定の指定は使わない。
   *
   * 実行ファイルに実行権が無いときの失敗は非同期に届き、呼び出し側の `try` では捕まらない(検出器が異常終了する)。
   *
   * @throws API が無い(7.0 系)・読めない・OS 用の実行ファイルが無くて動かせないとき。動かせるかは空の内容の解析で確かめる
   */
  async function nativeTypeScript(packageRequire) {
    const { API } = await import(pathToFileURL(packageRequire.resolve('typescript/sync')));
    const syntax = await import(pathToFileURL(packageRequire.resolve('typescript/ast')));
    const api = new API({});
    const forEachChild = (node, visit) => node.forEachChild(visit);
    const createSourceFile = (...compilerArguments) => {
      const [fileName, text, , , scriptKind] = compilerArguments;
      return api.createSourceFile(fileName, parsableText(text), { scriptKind }).sourceFile;
    };
    createSourceFile('probe.ts', '');
    return { ...syntax, forEachChild, createSourceFile };
  }

  /** @returns 先頭の BOM を除き、孤立サロゲートを U+FFFD にした内容。7.1 系は BOM で位置がずれ、孤立サロゲートで例外を投げる */
  function parsableText(text) {
    return Buffer.from(text.replace(/^\uFEFF+/, ''), 'utf8').toString('utf8');
  }
}

module.exports = { loadTypeScript };
