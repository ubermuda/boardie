/** A text in pieces. Every second one is a word that was searched for, or a part of it. */
export const parts = (text: string, words: string) => text.split(new RegExp(`(${words.split(' ').sort((a, b) => b.length - a.length).map((w) => w.replace(/[^\p{L}\p{N}]/gu, '\\$&')).join('|')})`, 'i'))
