/** Quote an toàn cho bash (single-quote). */
export const q = (s) => `'${String(s).replace(/'/g, `'\\''`)}'`;
