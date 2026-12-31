'use strict';

const path = require('node:path');

/**
 * コンパイラ API(`createSourceFile`)を持つ `typescript` を、`directories` の順、`nodePath` の項目の順に探して読み込む。
 *
 * API を持たないもの(7 系など)は飛ばして次の候補へ進む。候補の読み込みで出た例外は呼び出し側へそのまま出す。壊れた
 * `typescript` を「無い」と返すと、検査が黙って飛ぶ。
 *
 * @param places `directories` は探し始めるフォルダの絶対パス(そこから上の `node_modules` も見る。どこにも無ければ、node が環境変数
 *               `NODE_PATH` とホームの `.node_modules` などからも探す)、`nodePath` は環境変数 `NODE_PATH` の値
 * @returns 読み込んだ `typescript`。見つからない・見つかったどれも API を持たないなら undefined
 */
function loadTypeScript({ directories, nodePath }) {
  const fromDirectories = [...new Set(directories)]
    .map(directory => resolvedPathOf(() => require.resolve('typescript', { paths: [directory] })));
  // `require.resolve` は、リポジトリの 7 系を先に見つけると `NODE_PATH` へ進まないので、項目ごとに直に引く。
  const fromNodePath = (nodePath ?? '').split(path.delimiter).filter(Boolean)
    .map(directory => resolvedPathOf(() => require.resolve(path.resolve(directory, 'typescript'))));
  const candidates = [...fromDirectories, ...fromNodePath].filter(found => found !== undefined);
  for (const candidate of candidates) {
    const loaded = require(candidate);
    if (typeof loaded.createSourceFile === 'function') return loaded;
  }
  return undefined;

  /**
   * @param resolve `require.resolve` を呼ぶ関数
   * @returns 見つかったモジュールのパス。見つからなければ undefined
   */
  function resolvedPathOf(resolve) {
    try {
      return resolve();
    } catch {
      return undefined;
    }
  }
}

module.exports = { loadTypeScript };
