'use strict';
/**
 * `block-code-style-violation.sh` の検出器。標準入力の PreToolUse の入力(Edit / Write / MultiEdit)から書き換え後の
 * TypeScript / JavaScript の内容を組み、その編集で増えたコード規約の違反を 1 件 1 行で標準出力へ書く。
 *
 * 違反の種類と数え方・1 ファイル 1 関数の例外・テストとみなすファイル・ネストを数え直す境界・数える引数は、push 前の検査と共有する
 * `library/typescript/githooks/code-style-violations-of.cjs` の doc と定数だけが持つ。
 *
 * 終了コード: 0 = 増えた違反が無い・対象外のファイル / 1 = 違反を報告した / 3 = 構文解析器(`typescript` の
 * コンパイラ API)が見つからない。それ以外(捕まえていない例外)はフックが「走り切れなかった」として止める。
 *
 * 書き換え前から在った違反は数えない。既存の違反を抱えたファイルが、無関係な編集で止まらないようにするため。
 * 突き合わせに使う綴り(`key`)の組み方も `code-style-violations-of.cjs` が持つ。
 *
 * ESLint の `max-depth` との違いは hooks/README.md「ネストの数え方」、`max-params` との違いは「引数の数え方」。
 */

const fs = require('node:fs');
const path = require('node:path');
const { addedViolations } = require('../../library/typescript/githooks/added-violations.cjs');
const { codeStyleViolationsOf } = require('../../library/typescript/githooks/code-style-violations-of.cjs');
const { scriptKindNameOf } = require('../../library/typescript/githooks/script-kind-name-of.cjs');

const ParserUnavailable = 3;

/**
 * 1 ファイルの書き換えで増えた違反を、報告の本文と終了コードにして返す。
 *
 * @param hookInput PreToolUse の入力
 * @param env 環境変数(`CLAUDE_PROJECT_DIR` から `typescript` を探す)
 * @returns `report` は報告の本文(違反が無ければ空)、`exitCode` は上の終了コード
 */
function codeStyleViolations(hookInput, env) {
  const NoViolation = { report: '', exitCode: 0 };
  const toolInput = hookInput.tool_input ?? {};
  const filePath = path.resolve(hookInput.cwd ?? process.cwd(), String(toolInput.file_path ?? ''));
  if (scriptKindNameOf(filePath) === undefined) return NoViolation;

  const ts = loadTypeScript();
  if (ts === undefined) return { report: '', exitCode: ParserUnavailable };

  const current = readCurrent();
  const edited = contentAfterEdit(current);
  if (edited === undefined) return NoViolation;

  const previous = current === undefined ? [] : violationsIn(current);
  const added = addedViolations(violationsIn(edited), previous);
  if (added.length === 0) return NoViolation;
  const lines = added.map(violation => `[${violation.rule}] ${filePath}:${violation.line}: ${violation.message}`);
  return { report: `${lines.join('\n')}\n`, exitCode: 1 };

  /**
   * 対象リポジトリ(編集先のフォルダから上、`CLAUDE_PROJECT_DIR`、作業ディレクトリ)と `NODE_PATH` から
   * `typescript` を読み込む。
   *
   * library の `load-typescript.cjs` とはまとめない。あちらは API の無い 7 系を飛ばして次の候補へ進むので、まとめるとフックが
   * 今は通している編集を止めるようになる。
   *
   * @returns 見つからない・`createSourceFile` を持たない(コンパイラ API の無い 7 系など)なら undefined
   */
  function loadTypeScript() {
    const searchPaths = [path.dirname(filePath), env.CLAUDE_PROJECT_DIR, process.cwd()].filter(Boolean);
    const resolved = [{ paths: searchPaths }, undefined].map(tryResolve).find(found => found !== undefined);
    if (resolved === undefined) return undefined;
    const loaded = require(resolved);
    return typeof loaded.createSourceFile === 'function' ? loaded : undefined;
  }

  /**
   * @param options `require.resolve` へ渡す探索の指定
   * @returns 見つからなければ undefined
   */
  function tryResolve(options) {
    try {
      return require.resolve('typescript', options);
    } catch {
      return undefined;
    }
  }

  /** @returns 書き換え前の内容。ファイルがまだ無ければ undefined */
  function readCurrent() {
    try {
      return fs.readFileSync(filePath, 'utf8');
    } catch {
      return undefined;
    }
  }

  /**
   * @param text 書き換え前の内容
   * @returns 書き換え後の内容。置き換え元が見つからない(ツールのほうが失敗する)なら undefined
   */
  function contentAfterEdit(text) {
    if (typeof toolInput.content === 'string') return toolInput.content;
    const edits = Array.isArray(toolInput.edits) ? toolInput.edits : [toolInput];
    return edits.reduce(applyEdit, text);
  }

  /**
   * `contentAfterEdit` とこの関数の写しが code-style-report.py の `content_after_edit` / `apply_edit` にあり、
   * 片方を直したら両方を直す。
   *
   * @param text 適用前の内容(前の置き換えが失敗していれば undefined)
   * @param edit `old_string` / `new_string` / `replace_all` を持つ置き換え 1 件
   * @returns 適用後の内容。`text` が undefined か、`old_string` が見つからなければ undefined
   */
  function applyEdit(text, edit) {
    if (text === undefined) return undefined;
    const oldString = String(edit.old_string ?? '');
    const newString = String(edit.new_string ?? '');
    if (!text.includes(oldString)) return undefined;
    if (edit.replace_all === true) return text.split(oldString).join(newString);
    return text.replace(oldString, () => newString);
  }

  function violationsIn(text) {
    return codeStyleViolationsOf({ ts, filePath, text });
  }
}

const result = codeStyleViolations(JSON.parse(fs.readFileSync(0, 'utf8')), process.env);
process.stdout.write(result.report);
process.exitCode = result.exitCode;
