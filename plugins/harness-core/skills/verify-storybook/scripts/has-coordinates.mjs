/**
 * 手順が画面の座標を持つか。
 *
 * @param step 操作の手順
 * @returns `x` と `y` がどちらも有限の数なら `true`
 */
export function hasCoordinates(step) {
  return Number.isFinite(step.x) && Number.isFinite(step.y);
}
