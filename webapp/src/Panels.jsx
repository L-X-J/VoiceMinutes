import { offline, relay } from './environment'
import React, { useState, useRef, useEffect } from 'react'
import {
  AudioLines,
  Search,
  ChevronDown,
  Copy,
  Sparkles,
  Flag,
  NotebookPen,
  Check,
  Plus,
  SquarePen,
  ListChecks,
  ScanText,
  Target,
  RefreshCw,
  Trash2,
  X,
  LocateFixed,
} from 'lucide-react'
import { clock, minutes } from './data'

export function Transcript({ m, seek, time, playing, edit }) {
  const [filter, setFilter] = useState(''),
    [query, setQuery] = useState(''),
    [search, setSearch] = useState(false)
  const speakers = [...new Set(m.rows.map((r) => r.speaker))]
  const active = m.rows.findLastIndex((r) => r.start <= time)
  const list = useRef(),
    here = useRef()
  function follow() {
    if (!here.current) return
    const el = here.current,
      box = list.current
    box.scrollTop = el.offsetTop - box.clientHeight * 0.22
  }
  useEffect(() => {
    if (active > 1 || playing) follow()
    else if (list.current) list.current.scrollTop = 0
  }, [active, filter, playing])
  const rows = m.rows
    .map((r, i) => ({ ...r, i }))
    .filter(
      (r) => (!filter || filter === r.speaker) && r.text.toLowerCase().includes(query.toLowerCase()),
    )
  return (
    <section className="panel transcript">
      <div className="panelTop">
        <h2>
          <AudioLines />
          逐字稿
        </h2>
        <span className="grow" />
        {search ? (
          <div className="miniSearch">
            <input
              autoFocus
              placeholder="搜索发言"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
            />
            <button
              title="关闭搜索"
              onClick={() => {
                setSearch(false)
                setQuery('')
              }}
            >
              <X />
            </button>
          </div>
        ) : (
          <>
            <label className="filter">
              {filter || '全部发言人'}
              <ChevronDown size={14} />
              <select aria-label="筛选发言人" value={filter} onChange={(e) => setFilter(e.target.value)}>
                <option value="">全部发言人</option>
                {speakers.map((s) => (
                  <option key={s}>{s}</option>
                ))}
              </select>
            </label>
            <button title="搜索逐字稿" onClick={() => setSearch(true)}>
              <Search />
            </button>
          </>
        )}
      </div>
      <div className="scroll turns" ref={list}>
        {rows.map((r) => (
          <div
            key={r.i}
            ref={r.i === active ? here : null}
            className={'turn ' + (r.i === active ? 'current' : '')}
          >
            <button
              className={'avatar a' + (speakers.indexOf(r.speaker) % 5)}
              title="修改发言人"
              onClick={() => {
                setFilter('')
                edit('speaker', r)
              }}
            >
              {r.speaker.startsWith('发言人 ') ? r.speaker.slice(4) : r.speaker[0]}
            </button>
            <div className="speech">
              <div className="row">
                <button
                  className="person"
                  title="修改发言人"
                  onClick={() => {
                    setFilter('')
                    edit('speaker', r)
                  }}
                >
                  {r.speaker}
                </button>
                <button className="stamp" onClick={() => seek(r.start, true)}>
                  {clock(r.start)}
                </button>
                {r.i === active && <AudioLines size={16} className="accent" />}
                <span className="grow" />
                <button title="编辑原文" className="edit" onClick={() => edit('text', r)}>
                  <SquarePen size={15} />
                </button>
              </div>
              <button className="line" title="从这里播放" onClick={() => seek(r.start, true)}>
                {r.text}
              </button>
            </div>
          </div>
        ))}
        {!rows.length && (
          <div className="empty">
            {m.rows.length ? '没有匹配的发言' : '转写后可在这里按发言人回听。'}
          </div>
        )}
      </div>
    </section>
  )
}
export function Notes({ m, seek, patch, open, copy, edit, tab, setTab, run, job }) {
  const ref = (d) =>
    m.rows[d.ref] && (
      <button className="source" title="回听依据" onClick={() => seek(m.rows[d.ref].start, true)}>
        {clock(m.rows[d.ref].start)}
      </button>
    )
  return (
    <section className="panel notes">
      <div className="panelTop">
        {['AI 纪要', '笔记', '标记'].map((title, i) => (
          <button key={title} className={'tab ' + (tab === i ? 'on' : '')} onClick={() => setTab(i)}>
            {[<Sparkles key="s" />, <NotebookPen key="n" />, <Flag key="f" />][i]}
            {title}
            {i === 2 && m.marks.length > 0 && <small>{m.marks.length}</small>}
          </button>
        ))}
        <span className="grow" />
        {tab === 0 && m.summary && (
          <button title="重新生成纪要" onClick={run} disabled={!!job}>
            <RefreshCw size={16} />
          </button>
        )}
        {tab !== 2 && (
          <button title="复制" onClick={() => copy(tab ? m.notes : minutes(m))}>
            <Copy size={17} />
          </button>
        )}
      </div>
      {tab === 0 ? (
        <div className="scroll content">
          {m.summary ? (
            <>
              <h3>
                <ScanText />
                会议概览
              </h3>
              <p>{m.summary}</p>
              <h3>
                <Target />
                关键决议
              </h3>
              {m.decisions.length ? (
                m.decisions.map((d, i) => (
                  <div key={i} className="decision">
                    <b>{i + 1}</b>
                    <span>{d.text}</span>
                    {ref(d)}
                  </div>
                ))
              ) : (
                <p>未提取到明确决议</p>
              )}
            </>
          ) : (
            <div className="empty">
              <Sparkles />
              <h3>{m.task ? '转写任务已保存' : m.rows.length ? '逐字稿已就绪' : '录音已保存在本机'}</h3>
              <button className="primary" onClick={run} disabled={!!job}>
                {m.task ? '继续查询' : m.rows.length ? '生成纪要' : '转写并生成纪要'}
              </button>
              <p>{offline ? '离线版仅支持本地操作' : '确认后通过' + relay + '发送至阿里云百炼'}</p>
            </div>
          )}
          <h3>
            <ListChecks />
            待办事项{' '}
            <small>
              {m.tasks.filter((t) => t.done).length}/{m.tasks.length}
            </small>
            <span className="grow" />
            <button title="添加待办" onClick={() => edit('task')}>
              <Plus />
            </button>
          </h3>
          {m.tasks.map((t, i) => (
            <div className={'task ' + (t.done ? 'done' : '')} key={i}>
              <input
                type="checkbox"
                aria-label={t.text}
                checked={!!t.done}
                onChange={() =>
                  patch({ tasks: m.tasks.map((x, j) => (i === j ? { ...x, done: !x.done } : x)) })
                }
              />
              <button onClick={() => edit('task', { ...t, i })}>{t.text}</button>
              <span>{t.owner}</span>
              <span>{t.due}</span>
              {ref(t)}
            </div>
          ))}
        </div>
      ) : tab === 1 ? (
        <textarea
          className="noteText"
          placeholder="在这里记录想法，内容自动保存在本机…"
          aria-label="会议笔记"
          value={m.notes}
          onChange={(e) => patch({ notes: e.target.value })}
        />
      ) : (
        <div className="scroll content">
          {m.marks.map((t, i) => (
            <div className="markRow" key={t}>
              <button onClick={() => seek(t, true)}>
                <Flag className="gold" />
                {clock(t)}　{m.rows.findLast((r) => r.start <= t)?.text || '重点 ' + (i + 1)}
              </button>
              <button title="删除标记" onClick={() => patch({ marks: m.marks.filter((x) => x !== t) })}>
                <Trash2 />
              </button>
            </div>
          ))}
          {!m.marks.length && <p>在播放时点击小旗，标记重要片段。</p>}
        </div>
      )}
    </section>
  )
}
