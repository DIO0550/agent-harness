export function sample(a: boolean, b: boolean) {
  const bothSet = a && b;
  if (bothSet) return 1;
  return 0;
}
