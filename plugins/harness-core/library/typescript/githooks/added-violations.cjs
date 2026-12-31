'use strict';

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

module.exports = { addedViolations };
