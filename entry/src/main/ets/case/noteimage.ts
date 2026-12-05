// 从桌面 `zhiluo/src/noteimage.ts` 摘出的最小子集（鸿蒙端只需要正文引用片段）。
// `entry` 来自后端（`index_files/…`，stem 白名单已剔空格/括号），
// 这里只负责两种正文形态的语法差：md 用 `![]()`，html 用 `<img>`。

export function imageSnippet(entry: string, alt: string, isMd: boolean): string {
  const safeAlt = alt.replace(/[[\]"]/g, '').slice(0, 80)
  return isMd ? `![${safeAlt}](${entry})` : `<img src="${entry}" alt="${safeAlt}">`
}

export function attachmentSnippet(entry: string, name: string, isMd: boolean): string {
  const safeName = name.replace(/[[\]"]/g, '').slice(0, 80) || '附件'
  return isMd ? `[${safeName}](${entry})` : `<a href="${entry}">${safeName}</a>`
}
