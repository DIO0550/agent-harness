'use strict';
/**
 * `added-code-style-violations.sh` の検出器。作業ツリーの根をカレントにして、base と HEAD の共通の祖先の commit を引数に受け取り、
 * そこから HEAD までの差分で足したコード規約の違反を `[<規則>] <根からのパス>:<行>: <本文>` で標準出力へ 1 件 1 行で書く。
 *
 * 見るファイル・足したとみなすもの・見ない形は `added-code-style-violations.sh` の冒頭、違反の種類は `code-style-violations-of.cjs`。
 *
 * 終了コード: 0 = 調べ終えた(違反の有無は標準出力) / 3 = 使える構文解析器(`typescript`)が無い /
 * 1 = 調べられなかった(理由は標準エラー)。1 を「違反あり」に使わないのは、node が捕まえていない例外でも 1 で終わるため。
 */

const { spawnSync } = require('node:child_process');
const path = require('node:path');
const { addedViolations } = require('./added-violations.cjs');
const { codeStyleViolationsOf } = require('./code-style-violations-of.cjs');
const { loadTypeScript } = require('./load-typescript.cjs');
const { scriptKindNameOf } = require('./script-kind-name-of.cjs');

const ParserUnavailable = 3;
const RegularFileModes = ['100644', '100755'];
const ExcludingAttributes = ['linguist-generated', 'linguist-vendored'];

/**
 * @param mergeBase base と HEAD の共通の祖先の commit
 * @returns 次の 2 つを持つ値の Promise。`report` は違反の行(パスのバイト順、同じファイルの中は行の順。無ければ空)、`exitCode` は上の終了コード
 * @throws git が失敗した・object の中身を引けない・違反を数える途中で例外が起きた(深い式など)・使える `typescript` が無く、読み込みが
 *         例外を投げた候補があるとき
 */
async function addedCodeStyleViolations(mergeBase) {
  const changes = changesSinceMergeBase().filter(change => isRegularFile(change.newMode))
    .filter(change => scriptKindNameOf(change.newPath) !== undefined);
  const targets = withoutExcluded(changes).sort(byPathBytes);
  if (targets.length === 0) return { report: '', exitCode: 0 };

  const searchDirectories = new Set([process.cwd(), ...targets.map(change => path.resolve(path.dirname(change.newPath)))]);
  const ts = await loadTypeScript([...searchDirectories]);
  if (ts === undefined) return { report: '', exitCode: ParserUnavailable };

  const contents = contentsOf(targets.flatMap(blobIdsOf));
  const lines = targets.flatMap(reportLinesOf);
  return { report: lines.map(line => `${line}\n`).join(''), exitCode: 0 };

  /**
   * @param change 変わったファイル
   * @returns そのファイルで足した違反の報告の行(行の順)
   * @throws 検出器が落ちたとき(構文木を再帰で辿るので、深い式で落ちる)
   */
  function reportLinesOf(change) {
    try {
      return addedViolations(violationsAfter(change), violationsBefore(change)).sort((a, b) => a.line - b.line)
        .map(violation => `[${violation.rule}] ${change.newPath}:${violation.line}: ${violation.message}`);
    } catch (error) {
      throw new Error(`${change.newPath} を調べられません(${error})。` +
        `生成したコード・取り込んだコードなら、.gitattributes で ${ExcludingAttributes.join(' か ')} を付けると見ません`);
    }
  }

  function violationsAfter(change) {
    return codeStyleViolationsOf({ ts, filePath: change.newPath, text: contents.get(change.newId) });
  }

  /**
   * 名前を変えたファイルは古いパスで数える。新しいパスで数えると、名前を変えたせいで生まれた違反(関数名がファイル名と違う・
   * テストのファイルになって入れ子が違反になる)を、前から在ったとみなす。
   *
   * @returns 共通の祖先の側の違反。ファイルが無かった・通常のファイルでなかったなら空
   */
  function violationsBefore(change) {
    if (!isRegularFile(change.oldMode)) return [];

    return codeStyleViolationsOf({ ts, filePath: change.oldPath, text: contents.get(change.oldId) });
  }

  /**
   * @returns 共通の祖先から HEAD までに足した・変えた・名前を変えた・種類が変わったファイル。`oldMode` / `newMode` は git の mode、
   *          `oldId` / `newId` は中身の object の名前、`oldPath` / `newPath` は根からのパス(名前を変えていなければ同じ)
   */
  function changesSinceMergeBase() {
    // `diff.renames=false` のリポジトリでも名前の変更を見つけるよう、`-M` を渡す。
    const fields = gitOutput(['diff', '--raw', '-z', '-M', '--no-abbrev', '--no-color', '--no-ext-diff', '--no-textconv',
      '--diff-filter=AMRT', mergeBase, 'HEAD']).toString('utf8').split('\0');

    const changes = [];
    let index = 0;
    while (index < fields.length - 1) {
      const [oldMode, newMode, oldId, newId, status] = fields[index].slice(1).split(' ');

      const pathCount = status.startsWith('R') ? 2 : 1;
      const oldPath = fields[index + 1];
      const newPath = fields[index + pathCount];
      changes.push({ oldMode, newMode, oldId, newId, oldPath, newPath });

      index += 1 + pathCount;
    }

    return changes;
  }

  /** @returns `changes` のうち、新しいパスに `ExcludingAttributes` のどれも付いていないもの(`=false`・`-` 付き・未指定は付いていない) */
  function withoutExcluded(changes) {
    const paths = changes.map(change => `${change.newPath}\0`).join('');
    const fields = gitOutput(['check-attr', '-z', '--stdin', ...ExcludingAttributes], paths).toString('utf8').split('\0');

    const excluded = new Set(fields.filter(isMarkedPath));
    return changes.filter(change => !excluded.has(change.newPath));

    /** `git check-attr -z` は、パス・属性の名前・値の 3 つの欄を繰り返す。 */
    function isMarkedPath(_, index) {
      const isPathField = index % 3 === 0;
      return isPathField && ['set', 'true'].includes(fields[index + 2]);
    }
  }

  /** @returns `change` の新旧のうち、通常のファイルの側の object の名前 */
  function blobIdsOf(change) {
    return isRegularFile(change.oldMode) ? [change.oldId, change.newId] : [change.newId];
  }

  /**
   * @param ids 中身を読む object の名前
   * @returns object の名前 → 中身(文字列)
   * @throws 引けない object があるとき(`git cat-file --batch` は `<名前> missing` と書いて 0 で終わる)
   */
  function contentsOf(ids) {
    // 見出しの長さはバイト数なので、文字列にする前に切る。
    const output = gitOutput(['cat-file', '--batch'], ids.map(id => `${id}\n`).join(''));

    const contents = new Map();
    let position = 0;
    for (const id of ids) {
      const headingEnd = output.indexOf('\n', position);
      const heading = output.toString('utf8', position, headingEnd);
      const size = / blob ([0-9]+)$/.exec(heading)?.[1];
      if (size === undefined) throw new Error(`git cat-file で中身を読めません(${heading})`);

      const contentEnd = headingEnd + 1 + Number(size);
      contents.set(id, output.toString('utf8', headingEnd + 1, contentEnd));
      position = contentEnd + 1;
    }

    return contents;
  }

  /**
   * @param args git の引数
   * @param input 標準入力へ渡す文字列(省けば空)
   * @returns 標準出力(Buffer)
   * @throws git を起動できない・0 以外で終わったとき
   */
  function gitOutput(args, input) {
    // 既定の `maxBuffer`(1MB)では、超えた出力が途中で切れる。
    const result = spawnSync('git', args, { input, maxBuffer: Infinity });

    const failed = result.error !== undefined || result.status !== 0;
    if (failed) throw new Error(`git ${args[0]} が失敗しました(${result.error ?? result.stderr})`);

    return result.stdout;
  }

  function isRegularFile(mode) {
    return RegularFileModes.includes(mode);
  }

  /** パスを UTF-8 のバイト順に並べる比べ方。git の並びは設定 `diff.orderFile` で変わるので頼らない。 */
  function byPathBytes(a, b) {
    return Buffer.compare(Buffer.from(a.newPath), Buffer.from(b.newPath));
  }
}

// 失敗を node の既定に任せない。NODE_OPTIONS に --unhandled-rejections=warn があると、例外が起きても 0 で終わる。
addedCodeStyleViolations(process.argv[2]).then(result => {
  process.stdout.write(result.report);
  process.exitCode = result.exitCode;
}).catch(error => {
  process.stderr.write(`added-code-style-violations: ${error.message}\n`);
  process.exitCode = 1;
});
