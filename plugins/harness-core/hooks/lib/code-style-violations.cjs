'use strict';
/**
 * `block-code-style-violation.sh` の検出器。標準入力の PreToolUse の入力(Edit / Write / MultiEdit)から書き換え後の
 * TypeScript / JavaScript の内容を組み、その編集で増えた次の違反を 1 件 1 行で標準出力へ書く。
 *
 * | 報告のタグ | 違反 | 規範 |
 * | --- | --- | --- |
 * | `[combined-if-condition]` | `if` の条件に `&&` / `||` で組んだ式をそのまま置いた | rules/naming/naming.md「条件を組んだ式に名前を付ける」 |
 * | `[combined-ternary]` | 三項演算子の中(条件・2 つの枝)に三項演算子を置いた | 同上 |
 * | `[else-if-chain]` | `else` に `if` を続けた(`else if`・`if` 1 文だけを包んだ `else { if … }`)。連鎖 1 本を先頭の `if` で 1 件と数える | rules/naming/naming.md「条件を組んだ式に名前を付ける」 |
 * | `[one-function-per-file]` | トップレベルの関数が 2 つ以上ある、または関数名がファイル名と違う | rules/naming/naming.md「ファイル名」 |
 * | `[nesting-depth]` | ブロックのネストが 4 段目に入る文を置いた(4 段目以上の文をそれぞれ 1 件) | rules/coding/coding.md「ルール」 |
 * | `[parameter-count]` | 本体を持つ関数(関数宣言・関数式・アロー・メソッド・getter / setter・コンストラクタ)の引数が 4 つ以上。`this` 引数は数えず、残余引数・分割代入・引数プロパティは 1 つと数える | rules/coding/coding.md「関数のシグネチャ」 |
 * | `[test-nesting]` | テストのファイル(`TestFilePatterns`)で、グルーピングの呼び出し(`GroupingCallees` / `GroupingChainMembers`)の本体の中にグルーピングを置いた。内側を 1 件ずつ | rules/testing/testing.md「テストの書き方: ネスト禁止」 |
 *
 * 終了コード: 0 = 増えた違反が無い・対象外のファイル / 1 = 違反を報告した / 3 = 構文解析器(`typescript` の
 * コンパイラ API)が見つからない。それ以外(捕まえていない例外)はフックが「走り切れなかった」として止める。
 *
 * 書き換え前から在った違反は数えない。既存の違反を抱えたファイルが、無関係な編集で止まらないようにするため。
 * 違反は規則と報告の本文(式・関数名・文の見出しを空白を詰めて書いたもの、関数名と数えた引数の名前の並び、
 * グルーピングの名前の並びと名前の引数。行番号・深さ・型・既定値は入れない)で突き合わせるので、同じ綴りの違反を
 * 書き換え前と同じ数だけ持つ編集は通る。
 *
 * ネストの段に数える文は `NestingStatementKinds`(`else if` は前の `if` と同じ段)、数え直す境界は `restartsNesting` が持つ。
 * ESLint の `max-depth` との違いは hooks/README.md「ネストの数え方」、`max-params` との違いは「引数の数え方」。
 */

const fs = require('node:fs');
const path = require('node:path');

const ParserUnavailable = 3;
const MaxNestingDepth = 3;
const MaxParameters = 3;

/**
 * 1 ファイルの書き換えで増えた違反を、報告の本文と終了コードにして返す。
 *
 * @param hookInput PreToolUse の入力
 * @param env 環境変数(`CLAUDE_PROJECT_DIR` から `typescript` を探す)
 * @returns `report` は報告の本文(違反が無ければ空)、`exitCode` は上の終了コード
 */
function codeStyleViolations(hookInput, env) {
  const NoViolation = { report: '', exitCode: 0 };
  const ScriptKindByExtension = {
    '.ts': 'TS', '.mts': 'TS', '.cts': 'TS', '.tsx': 'TSX',
    '.js': 'JSX', '.mjs': 'JSX', '.cjs': 'JSX', '.jsx': 'JSX',
  };
  // 1 ファイル 1 関数は、関数を束ねるのが役目のファイル(公開 API の index・テスト・型宣言・ストーリー・設定)を除く。
  const TestFilePatterns = [/\.(test|spec)\.[^/]+$/, /(^|\/)__tests__\//];
  const OneFunctionExemptions = [/(^|\/)index\.[^/]+$/, /\.d\.[cm]?ts$/, /\.(stories|config)\.[^/]+$/, ...TestFilePatterns];
  // グルーピングとみなす呼び出しは、名前の並びが GroupingCallees のどれかで始まり、残りが GroupingChainMembers だけで、本体の関数を引数に持つもの。
  const GroupingCallees = [['describe'], ['fdescribe'], ['xdescribe'], ['context'], ['xcontext'], ['suite'], ['test', 'describe']];
  // 連なりの名前を一覧で閉じるのは、Playwright の `context.route(…)` のように同じ名前で始まる別の呼び出しを数えないため。
  const GroupingChainMembers = new Set([
    'each', 'for', 'only', 'skip', 'concurrent', 'sequential', 'shuffle', 'skipIf', 'runIf', 'fixme', 'serial', 'parallel',
  ]);
  const toolInput = hookInput.tool_input ?? {};
  const filePath = path.resolve(hookInput.cwd ?? process.cwd(), String(toolInput.file_path ?? ''));
  const posixPath = filePath.split(path.sep).join('/');
  const scriptKindName = ScriptKindByExtension[path.extname(filePath)];
  if (scriptKindName === undefined) return NoViolation;

  const ts = loadTypeScript();
  if (ts === undefined) return { report: '', exitCode: ParserUnavailable };

  const LogicalOperators = new Set([ts.SyntaxKind.AmpersandAmpersandToken, ts.SyntaxKind.BarBarToken]);
  // `try` の本体・`catch`・`finally` は try の 1 段の中。`case`・ラベル付き文・素のブロック・`namespace` の本体は段に数えない。
  const NestingStatementKinds = new Set([
    ts.SyntaxKind.IfStatement, ts.SyntaxKind.SwitchStatement, ts.SyntaxKind.TryStatement, ts.SyntaxKind.DoStatement,
    ts.SyntaxKind.WhileStatement, ts.SyntaxKind.WithStatement, ts.SyntaxKind.ForStatement, ts.SyntaxKind.ForInStatement,
    ts.SyntaxKind.ForOfStatement,
  ]);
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
   * `contentAfterEdit` とこの関数の写しが python-code-style-violations.py の `content_after_edit` / `apply_edit` にあり、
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

  /**
   * @param text ファイルの内容
   * @returns 違反の一覧(`rule` / `line` / `message` と、書き換え前後の突き合わせに使う `key`)
   */
  function violationsIn(text) {
    const source = ts.createSourceFile(filePath, text, ts.ScriptTarget.Latest, true, ts.ScriptKind[scriptKindName]);
    const nodes = nodesUnder(source, () => true);
    const conditionViolations = nodes.filter(ts.isIfStatement).filter(combinesConditions).map(combinedIfViolation);
    const ternaryViolations = nodes.filter(ts.isConditionalExpression).filter(isInsideTernary).map(combinedTernaryViolation);
    const chainViolations = nodes.filter(ts.isIfStatement).filter(startsElseIfChain).map(elseIfChainViolation);
    return [...conditionViolations, ...ternaryViolations, ...chainViolations, ...functionPerFileViolations(source),
      ...nestingDepthViolations(nodes), ...parameterCountViolations(nodes), ...testNestingViolations(nodes)];
  }

  /**
   * @param root 走査の起点(結果に含めない)
   * @param shouldEnter その節の子孫まで降りるか
   * @returns `root` の子孫を行きがけ順に並べたもの
   */
  function nodesUnder(root, shouldEnter) {
    const children = [];
    ts.forEachChild(root, child => {
      children.push(child);
    });
    return children.flatMap(child => [child, ...(shouldEnter(child) ? nodesUnder(child, shouldEnter) : [])]);
  }

  /** @returns `if` の条件が、関数をまたがずに `&&` / `||` を含むか */
  function combinesConditions(statement) {
    const conditionNodes = [statement.expression, ...nodesUnder(statement.expression, node => !ts.isFunctionLike(node))];
    return conditionNodes.some(node => ts.isBinaryExpression(node) && LogicalOperators.has(node.operatorToken.kind));
  }

  /** @returns 祖先に三項演算子があるか(条件型 `A extends B ? C : D` は別の構文なので数えない) */
  function isInsideTernary(expression) {
    return ancestorsOf(expression).some(ts.isConditionalExpression);
  }

  /**
   * @param statement `if` 文
   * @returns `else` に続く `if`(`else { if … }` のようにブロックが `if` 1 文だけを持つ形も含む)。
   *          `else` が無い・`if` 以外の文が続く・ブロックに他の文もあるなら undefined
   */
  function nextIfOf(statement) {
    const next = statement.elseStatement;
    if (next === undefined) return undefined;

    if (ts.isIfStatement(next)) return next;

    const holdsOnlyIf = ts.isBlock(next) && next.statements.length === 1 && ts.isIfStatement(next.statements[0]);
    return holdsOnlyIf ? next.statements[0] : undefined;
  }

  /** @returns `else` に `if` が続き、自分は前の `if` の `else` に続く `if` ではないか(連鎖 1 本を先頭の `if` で 1 件と数える) */
  function startsElseIfChain(statement) {
    const owner = ts.isBlock(statement.parent) ? statement.parent.parent : statement.parent;
    const continuesChain = ts.isIfStatement(owner) && nextIfOf(owner) === statement;
    if (continuesChain) return false;

    return nextIfOf(statement) !== undefined;
  }

  /**
   * @param nodes 構文木の節(行きがけ順)
   * @returns 段を増やす文のうち、4 段目以上に入るもの(`else if` は前の `if` と同じ段なので報告しない)
   */
  function nestingDepthViolations(nodes) {
    return nodes.filter(addsNestingLevel).filter(statement => nestingDepthOf(statement) > MaxNestingDepth)
      .map(statement =>
        violationAt(statement, 'nesting-depth', `${nestingHeadingOf(statement)} — ブロックのネストは ${MaxNestingDepth} 段まで`));
  }

  /** @returns `node` が段を増やす文か(`else` に直接続く `if` は前の `if` と同じ段なので増やさない) */
  function addsNestingLevel(node) {
    if (!NestingStatementKinds.has(node.kind)) return false;
    const continuesElse = ts.isIfStatement(node.parent) && node.parent.elseStatement === node;
    return !continuesElse;
  }

  /** @returns 段を数え直す境界(関数・メソッド・getter / setter・constructor・アロー・static ブロック)か */
  function restartsNesting(node) {
    return ts.isFunctionLike(node) || ts.isClassStaticBlockDeclaration(node);
  }

  /** @returns `statement` が入る段(数え直す境界の直下の文が 1 段目) */
  function nestingDepthOf(statement) {
    return 1 + [...ancestorsInScope(statement)].filter(addsNestingLevel).length;
  }

  /** @returns `node` の祖先を近い順に、数え直す境界の手前まで並べたもの */
  function* ancestorsInScope(node) {
    for (let ancestor = node.parent; ancestor !== undefined; ancestor = ancestor.parent) {
      if (restartsNesting(ancestor)) return;
      yield ancestor;
    }
  }

  /**
   * @param statement 段を増やす文
   * @returns 文の先頭から本体の手前までの綴り(空白を詰める。本体の前のコメントは含めない)。`try` は `try`、`do` は本体を含めず
   *          `do … while (<条件>)`。構文エラーで `)` が欠けた文も、構文木が回復した本体の手前までを返す
   */
  function nestingHeadingOf(statement) {
    if (ts.isTryStatement(statement)) return 'try';
    if (ts.isDoStatement(statement)) return `do … while (${flattened(statement.expression.getText())})`;
    return flattened(statement.getSourceFile().text.slice(statement.getStart(), nestingBodyOf(statement).pos));
  }

  /**
   * @param statement `try` と `do` を除く、段を増やす文
   * @returns 文の本体(`if` は then、`switch` は `case` を並べたブロック、ループと `with` は本体の文)
   */
  function nestingBodyOf(statement) {
    if (ts.isIfStatement(statement)) return statement.thenStatement;
    if (ts.isSwitchStatement(statement)) return statement.caseBlock;
    return statement.statement;
  }

  /**
   * @param nodes 構文木の節
   * @returns 本体を持つ関数のうち、数える引数が MaxParameters を超える関数の違反
   */
  function parameterCountViolations(nodes) {
    return nodes.filter(isFunctionWithBody).map(node => ({ node, parameters: countedParameters(node) }))
      .filter(({ parameters }) => parameters.length > MaxParameters)
      .map(({ node, parameters }) =>
        violationAt(node, 'parameter-count', `${parameterListOf(node, parameters)} — 引数は ${MaxParameters} つまで`));
  }

  /** @returns `node` が本体を持つ関数か(本体の無いオーバーロード・`declare` と、関数型の注釈は持たない) */
  function isFunctionWithBody(node) {
    return ts.isFunctionLike(node) && node.body !== undefined;
  }

  /** @returns `node` の引数のうち、`this` 引数を除いたもの */
  function countedParameters(node) {
    return node.parameters.filter(parameter => parameter.name.getText() !== 'this');
  }

  /**
   * @param node 本体を持つ関数
   * @param counted `node` の数えた引数
   * @returns `<関数名>(<引数の並び>)`。アローは `(<引数の並び>) =>`、コンストラクタは `constructor(…)`、名前の無い関数は `function (…)`
   */
  function parameterListOf(node, counted) {
    const parameters = counted.map(parameterSpelling).join(', ');
    if (ts.isArrowFunction(node)) return `(${parameters}) =>`;
    const name = ts.isConstructorDeclaration(node) ? 'constructor' : node.name?.getText();
    return name ? `${flattened(name)}(${parameters})` : `function (${parameters})`;
  }

  /** @returns 引数の名前(残余引数は `...` を付ける。型・既定値・修飾子は含めない) */
  function parameterSpelling(parameter) {
    const rest = parameter.dotDotDotToken === undefined ? '' : '...';
    return `${rest}${bindingSpelling(parameter.name)}`;
  }

  /** @returns 識別子はその名前、分割代入は中身を伏せた `{…}` / `[…]` */
  function bindingSpelling(name) {
    if (ts.isObjectBindingPattern(name)) return '{…}';
    if (ts.isArrayBindingPattern(name)) return '[…]';
    return name.getText();
  }

  /**
   * @param nodes 構文木の節(行きがけ順)
   * @returns テストのファイルで、グルーピングの本体の中に置いたグルーピング(テストのファイルでなければ空)
   */
  function testNestingViolations(nodes) {
    if (!matchesAnyPattern(TestFilePatterns)) return [];
    return nodes.map(node => ({ node, names: groupingNamesOf(node) })).filter(({ names }) => names !== undefined)
      .filter(({ node }) => isInsideGrouping(node))
      .map(({ node, names }) =>
        violationAt(node, 'test-nesting', `${groupingHeadingOf(node, names)} — グルーピングの中にグルーピングを置かない`));
  }

  /**
   * @returns `node` が、本体の関数を引数に持つグルーピングの呼び出しなら、その名前の並び。グルーピングの呼び出しでなければ undefined
   *
   * 呼び出しの連なりのいちばん外側だけを数える。`describe.skipIf(() => ci)('b', …)` の条件を渡す側まで数えると、入れ子 1 つを 2 件と報告する。
   */
  function groupingNamesOf(node) {
    if (!ts.isCallExpression(node)) return undefined;
    if (isCalledFurther(node)) return undefined;
    if (!node.arguments.some(ts.isFunctionLike)) return undefined;
    const names = calleeNamesOf(node.expression);
    const leadingNames = GroupingCallees.find(candidate => candidate.every((name, index) => names[index] === name));
    if (leadingNames === undefined) return undefined;
    return names.slice(leadingNames.length).every(name => GroupingChainMembers.has(name)) ? names : undefined;
  }

  /** @returns `node` が、呼び出し・タグ付きテンプレートの呼び出される式(タグ)の位置にあるか */
  function isCalledFurther(node) {
    const owner = node.parent;
    if (ts.isCallExpression(owner)) return owner.expression === node;
    return ts.isTaggedTemplateExpression(owner) && owner.tag === node;
  }

  /**
   * @returns `node` が、グルーピングの呼び出しの引数に渡した関数(本体)の内側にあるか(呼び出される式の側は、連なりの内側の呼び出しで
   *          グルーピングと数えないので数えない)
   *
   * いちばん近い関数で区切ると、forEach などを挟んだ入れ子を取りこぼすので、関数をまたいで祖先を見る。
   */
  function isInsideGrouping(node) {
    return ancestorsOf(node).some(isGroupingBody);
  }

  /**
   * @returns `node` が、グルーピングの呼び出しの引数に渡した関数か
   *
   * 引数の中にあるかは見ない。呼び出しの子の関数のうち引数でないもの(呼び出される式の位置の関数・型引数の関数型)を持つ呼び出しは、
   * 名前を読めないか、中に呼び出しを置けないので、グルーピングの入れ子の判定に効かない。
   */
  function isGroupingBody(node) {
    return ts.isFunctionLike(node) && groupingNamesOf(node.parent) !== undefined;
  }

  /**
   * @param callee 呼び出される式
   * @returns 呼び出しとタグ付きテンプレートを外して読んだ名前の並び(`describe.each(t)` は `['describe', 'each']`)。
   *          名前でない式(`a[0]` など)を含むなら、その位置に空文字を置く
   */
  function calleeNamesOf(callee) {
    if (ts.isIdentifier(callee)) return [callee.text];
    if (ts.isPropertyAccessExpression(callee)) return [...calleeNamesOf(callee.expression), callee.name.text];
    if (ts.isCallExpression(callee)) return calleeNamesOf(callee.expression);
    if (ts.isTaggedTemplateExpression(callee)) return calleeNamesOf(callee.tag);
    return [''];
  }

  /**
   * @param call グルーピングの呼び出し
   * @param names `call` の名前の並び
   * @returns 名前の並びと名前の引数(第 1 引数)の綴り(`describe.each('n=%i')`)。表・条件・オプションの引数は含めない。
   *          第 1 引数が本体の関数なら括弧の中は空
   */
  function groupingHeadingOf(call, names) {
    const [nameArgument] = call.arguments;
    const name = ts.isFunctionLike(nameArgument) ? '' : flattened(nameArgument.getText());
    return `${names.join('.')}(${name})`;
  }

  function ancestorsOf(node) {
    return node.parent === undefined ? [] : [node.parent, ...ancestorsOf(node.parent)];
  }

  function combinedIfViolation(statement) {
    const condition = flattened(statement.expression.getText());
    return violationAt(statement.expression, 'combined-if-condition', `if (${condition}) — 条件を名前の付いた変数へ入れる`);
  }

  function combinedTernaryViolation(expression) {
    const ternary = flattened(expression.getText());
    return violationAt(expression, 'combined-ternary', `${ternary} — 三項演算子の中に三項演算子を置かない`);
  }

  function elseIfChainViolation(statement) {
    const condition = flattened(statement.expression.getText());
    return violationAt(statement, 'else-if-chain', `if (${condition}) … else if — else if を連ねない`);
  }

  /**
   * @param source 構文木
   * @returns トップレベルの関数のうち、名前がファイル名と違うもの(例外のファイルは空)
   */
  function functionPerFileViolations(source) {
    if (matchesAnyPattern(OneFunctionExemptions)) return [];
    const fileName = comparableName(path.basename(filePath, path.extname(filePath)));
    const mismatched = source.statements.flatMap(topLevelFunctions).filter(({ name }) => name !== undefined)
      .filter(({ name }) => comparableName(name) !== fileName);
    return mismatched.map(({ node, name }) =>
      violationAt(node, 'one-function-per-file', `${name} — 1 ファイルの関数は 1 つで、関数名 = ファイル名にする`));
  }

  /**
   * @param statement トップレベルの文
   * @returns その文が置く関数(`name` が undefined なのは無名の default export。ファイルの関数として数えない)。
   *          `isFunctionWithBody` に当たらない宣言と、呼び出しで包んだ関数(`memo(() => …)`)は含めない
   */
  function topLevelFunctions(statement) {
    if (ts.isFunctionDeclaration(statement)) {
      return isFunctionWithBody(statement) ? [{ node: statement, name: statement.name?.text }] : [];
    }
    if (ts.isVariableStatement(statement)) {
      return statement.declarationList.declarations.filter(declaresFunction)
        .map(declaration => ({ node: declaration, name: declaration.name.getText() }));
    }
    return [];
  }

  function declaresFunction(declaration) {
    const initializer = declaration.initializer && ts.skipOuterExpressions(declaration.initializer);
    return initializer !== undefined && ts.isFunctionLike(initializer);
  }

  /** @returns 大文字・小文字と区切り(`-` / `_` / `.`)を無視して比べられる綴り(`use-foo` と `useFoo` を同じにする) */
  function comparableName(name) {
    return name.toLowerCase().replace(/[-_.]/g, '');
  }

  /** @returns 編集先のパス(`/` 区切り)が `patterns` のどれかに当たるか */
  function matchesAnyPattern(patterns) {
    return patterns.some(pattern => pattern.test(posixPath));
  }

  function flattened(text) {
    return text.replace(/\s+/g, ' ');
  }

  function violationAt(node, rule, message) {
    const line = node.getSourceFile().getLineAndCharacterOfPosition(node.getStart()).line + 1;
    return { rule, line, message, key: `${rule}\u0000${message}` };
  }

  /**
   * @param after 書き換え後の違反
   * @param before 書き換え前の違反
   * @returns `after` のうち、同じ `key` の違反を `before` が持つ数を超えた分
   */
  function addedViolations(after, before) {
    const remaining = new Map();
    before.forEach(violation => remaining.set(violation.key, (remaining.get(violation.key) ?? 0) + 1));
    return after.filter(violation => {
      const count = remaining.get(violation.key) ?? 0;
      remaining.set(violation.key, count - 1);
      return count <= 0;
    });
  }
}

const result = codeStyleViolations(JSON.parse(fs.readFileSync(0, 'utf8')), process.env);
process.stdout.write(result.report);
process.exitCode = result.exitCode;
