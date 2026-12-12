import { openDB } from 'idb'
import samples from './sample.json'
export const pad = (n) => String(n).padStart(2, '0')
export function clock(t) {
  t = Math.floor(t || 0)
  return (
    (t >= 3600 ? pad(Math.floor(t / 3600)) + ':' : '') + pad(Math.floor(t / 60) % 60) + ':' + pad(t % 60)
  )
}
export const date = (s) => {
  const d = new Date(s)
  return (
    d.getFullYear() +
    '年' +
    (d.getMonth() + 1) +
    '月' +
    d.getDate() +
    '日 ' +
    pad(d.getHours()) +
    ':' +
    pad(d.getMinutes())
  )
}
export const blank = { notes: '', rows: [], tasks: [], decisions: [], marks: [], summary: '' }
const summaries = [
  '本次会议明确了新版本的三项重点：优化首页布局、提升搜索体验，并制定灰度发布计划。设计与研发本周完成交付和联调，下周进入测试和灰度阶段。',
  '五位重度用户中有三位提到查找历史记录耗时。团队计划验证按日期筛选的原型。',
  '团队讨论了按钮的尺寸和圆角规范，决定先从设置页面开始统一。',
  '团队将先面向社区介绍产品，并收集反馈用于官网改版。',
  '搜索接口联调已完成，研发将通过压力测试确定上线时间。',
]
const decisions = [
  [
    ['首页采用第二版设计，首屏保留搜索框和最近访问。', 3],
    ['本期上线关键词联想和拼写纠错，语义搜索延后。', 7],
    ['下周三向 10% 的用户开放新版本，观察三天。', 10],
  ],
  [['制作按日期筛选的原型。', 1]],
  [['保留大中小三档按钮。', 1]],
  [['先在社区发布产品介绍。', 0]],
  [['根据压力测试结果确认上线时间。', 1]],
]
const tasks = [
  ['交付首页设计稿和交互说明', '陈雨桐', '周三', 4],
  ['完成搜索接口联调', '周明', '周五', 7],
  ['准备灰度反馈问卷', '苏晴', '下周二', 11],
]
export const initial = samples.map((s, i) => ({
  ...blank,
  ...s,
  summary: summaries[i],
  decisions: decisions[i].map(([text, ref]) => ({ text, ref })),
  tasks: i ? [] : tasks.map(([text, owner, due, ref]) => ({ text, owner, due, ref })),
  marks: i ? [] : [31.91, 100.52],
}))
const db = openDB('VoiceMinutes-web', 1, {
  upgrade(d) {
    d.createObjectStore('library')
    d.createObjectStore('audio')
  },
})
export async function load() {
  return (await db).get('library', 'items')
}
export async function save(items, id, blob) {
  const tx = (await db).transaction(['library', 'audio'], 'readwrite')
  tx.objectStore('library').put(items, 'items')
  if (id) {
    const store = tx.objectStore('audio')
    if (blob) store.put(blob, id)
    else store.delete(id)
  }
  await tx.done
}
export async function audioFor(m) {
  if (!m.sample) return (await db).get('audio', m.id)
  const src = window.vmAudio?.[m.id] || './' + m.id + '.mp3'
  return (await fetch(src)).blob()
}
export function transcript(m) {
  return m.rows.map((r) => clock(r.start) + '  ' + r.speaker + '  ' + r.text).join('\n\n')
}
export function minutes(m) {
  return [
    '# ' + m.title,
    date(m.date),
    '## 会议概览',
    m.summary,
    '## 关键决议',
    ...m.decisions.map((d) => '- ' + d.text),
    '## 待办事项',
    ...m.tasks.map(
      (t) => '- [' + (t.done ? 'x' : ' ') + '] ' + [t.text, t.owner, t.due].filter(Boolean).join(' · '),
    ),
    '## 笔记',
    m.notes,
    '## 重点标记',
    m.marks.map(clock).join(' / '),
  ].join('\n\n')
}
export function srt(m) {
  const time = (n) => {
    const ms = Math.round(n * 1000)
    return (ms < 3600000 ? '00:' : '') + clock(ms / 1000) + ',' + String(ms % 1000).padStart(3, '0')
  }
  return m.rows
    .map(
      (r, i) =>
        i +
        1 +
        '\n' +
        time(r.start) +
        ' --> ' +
        time(r.end > r.start ? r.end : m.rows[i + 1]?.start || m.duration) +
        '\n' +
        r.speaker +
        '：' +
        r.text,
    )
    .join('\n\n')
}
export function download(name, file) {
  const a = document.createElement('a')
  a.href = URL.createObjectURL(
    typeof file === 'string' ? new Blob([file], { type: 'text/plain;charset=utf-8' }) : file,
  )
  a.download = name.replace(/[\\/:*?"<>|]/g, '_')
  a.click()
  setTimeout(() => URL.revokeObjectURL(a.href), 60000)
}
