'use strict';

const path = require('node:path');

const ScriptKindByExtension = {
  '.ts': 'TS', '.mts': 'TS', '.cts': 'TS', '.tsx': 'TSX',
  '.js': 'JSX', '.mjs': 'JSX', '.cjs': 'JSX', '.jsx': 'JSX',
};

/**
 * @param filePath ファイルのパス
 * @returns 拡張子に対応する `typescript` の `ScriptKind` の名前。対象の拡張子でなければ undefined
 */
function scriptKindNameOf(filePath) {
  return ScriptKindByExtension[path.extname(filePath)];
}

module.exports = { scriptKindNameOf };
