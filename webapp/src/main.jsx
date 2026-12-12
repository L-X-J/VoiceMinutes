import { offline, relay } from './environment'
import { compressionThreshold } from './encoding'
import React, { useState, useEffect, useRef } from 'react'
import { createRoot } from 'react-dom/client'
import {
  ChevronRight,
  ChevronDown,
  PanelLeft,
  Mic,
  Upload,
  Search,
  Star,
  LibraryBig,
  ListChecks,
  Settings as Gear,
  AudioLines,
  FileAudio2,
  HardDrive,
  Ellipsis,
  CalendarDays,
  Clock3,
  UsersRound,
  Download,
  SquarePen,
  Trash2,
  Plus,
  Check,
  ShieldCheck,
  FolderOpen,
  CloudCheck,
  Flag,
  FileText,
  X,
  Headphones,
} from 'lucide-react'
import Player from './Player'
import { Transcript, Notes } from './Panels'
import { Editor, Modal, Recorder, Settings } from './Dialogs'
import {
  clock,
  date,
  initial,
  load,
  save,
  audioFor,
  blank,
  minutes,
  transcript,
  srt,
  download,
} from './data'
import { durationOf, generate } from './audio'
import './style.css'

function App() {
  const [items, setItems] = useState([]),
    [selected, select] = useState(''),
    [page, view] = useState('加载中')
  const [modal, open] = useState(''),
    [target, setTarget] = useState(),
    [tab, setTab] = useState(0),
    [side, setSide] = useState(false),
    [mobile, setMobile] = useState(false)
  const [blob, attach] = useState(),
    [playing, setPlaying] = useState(false),
    [time, setTime] = useState(0),
    [query, search] = useState('')
  const [message, say] = useState(''),
    [job, setJob] = useState(''),
    [saved, indicate] = useState(''),
    [drag, drop] = useState(false)
  const [config, configure] = useState({ key: '', workspace: '', model: 'qwen-plus' })
  const [split, resize] = useState(50)
  function move(x) {
    resize(Math.max(38, Math.min(62, Math.round(x))))
  }
  const player = useRef(),
    input = useRef(),
    timer = useRef(),
    all = useRef([]),
    abort = useRef(),
    version = useRef(0)
  const m = items.find((x) => x.id === selected),
    close = () => open('')
  function toast(text) {
    say(text)
    clearTimeout(timer.current)
    timer.current = setTimeout(() => say(''), 4000)
  }
  function edit(kind, row) {
    setTarget({ kind, row })
    open('edit')
  }
  function go(p, id = '') {
    view(p)
    search('')
    select(id)
    setMobile((x) => (x === null ? null : false))
    close()
    if (id && id !== selected) {
      setTime(0)
      setPlaying(false)
      attach(null)
      setTab(0)
      setSide(!all.current.find((x) => x.id === id)?.rows.length)
    }
  }
  useEffect(() => {
    load()
      .then((list) => {
        const records = list ?? initial
        setItems(records)
        all.current = records
        if (records.length) go('', records[0].id)
        else go('全部会议')
      })
      .catch(() => view('无法打开浏览器存储，请允许站点保存数据并刷新'))
  }, [])
  useEffect(() => {
    if (!m) return
    let stale = false
    audioFor(m)
      .then((b) => {
        if (!stale) {
          attach(b)
          if (!b) toast('找不到本地录音')
        }
      })
      .catch(() => toast('读取录音失败'))
    return () => {
      stale = true
    }
  }, [selected])
  async function write(list, id, file) {
    const v = ++version.current
    indicate('保存中')
    try {
      const pending = save(list, id, file)
      if (id) await pending
      all.current = list
      setItems(list)
      await pending
      if (v === version.current) indicate('已保存到本机')
      return true
    } catch {
      indicate('保存失败')
      toast('本地写入失败，请检查浏览器存储空间并导出备份')
      return false
    }
  }
  function patch(values, id = selected) {
    return write(all.current.map((x) => (x.id === id ? { ...x, ...values } : x)))
  }
  async function add(file, title, marks = [], duration = 0) {
    if (!file || job) return false
    setJob('读取录音信息')
    try {
      const seconds = duration > 0 ? duration : await durationOf(file)
      const rec = {
        ...blank,
        id: crypto.randomUUID(),
        date: new Date().toISOString(),
        title: title || file.name.replace(/\.[^.]+$/, '') || '新录音',
        duration: seconds,
        marks,
        filename: file.name,
      }
      setJob('保存原始录音到本机')
      if (await write([rec, ...all.current], rec.id, file)) {
        go('', rec.id)
        toast('录音已保存在本机')
        return true
      }
    } catch (e) {
      toast(e.message)
    } finally {
      setJob('')
    }
    return false
  }
  async function process() {
    close()
    const c = (abort.current = new AbortController())
    try {
      await generate(
        m,
        config,
        async (values) => {
          if (!(await patch(values, m.id))) throw Error('存储失败，请先核对百炼任务记录')
        },
        setJob,
        c.signal,
        blob,
      )
      toast('纪要已生成')
    } catch (e) {
      toast(c.signal.aborted ? '已停止等待，已提交的任务仍可能计费' : e.message)
    } finally {
      setJob('')
      abort.current = null
    }
  }
  function run() {
    if (offline) {
      open('offline')
      return
    }
    if (!config.key) {
      toast('请先填写北京百炼 API Key')
      open('settings')
      return
    }
    if (!m.rows.length && m.duration > 7200) {
      toast('转写仅支持 2 小时以内的录音')
      return
    }
    if (!m.rows.length && !blob) {
      toast('录音暂不可用')
      return
    }
    open('confirm')
  }
  function play() {
    const a = player.current
    if (!a || !blob) return
    if (a.paused) a.play().catch(() => toast('浏览器无法播放此音频'))
    else a.pause()
  }
  function seek(t, auto = false) {
    if (!player.current || !blob) return
    const sec = Math.min(m.duration, Math.max(0, t))
    player.current.currentTime = sec
    setTime(sec)
    if (auto && player.current.paused) play()
  }
  function toggleMark() {
    const exists = m.marks.some((t) => Math.abs(t - time) < 0.6)
    patch({
      marks: exists
        ? m.marks.filter((t) => Math.abs(t - time) >= 0.6)
        : [...m.marks, time].sort((a, b) => a - b),
    })
    toast(exists ? '已移除标记' : '已标记 ' + clock(time))
  }
  function find() {
    go('全部会议')
    requestAnimationFrame(() => document.querySelector('#search')?.focus())
  }
  useEffect(() => {
    function key(e) {
      if (modal || e.isComposing) return
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault()
        find()
        return
      }
      if (e.key === 'Escape') setMobile(false)
      if (!m || e.target.closest('input,textarea,button,select,[role=slider]')) return
      if (e.code === 'Space') {
        e.preventDefault()
        play()
      }
      if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
        e.preventDefault()
        seek(time + (e.key === 'ArrowLeft' ? -10 : 10))
      }
    }
    function warn(e) {
      if (modal === 'record' || job || saved === '保存失败') {
        e.preventDefault()
        e.returnValue = true
      }
    }
    window.addEventListener('keydown', key)
    window.addEventListener('beforeunload', warn)
    return () => {
      window.removeEventListener('keydown', key)
      window.removeEventListener('beforeunload', warn)
    }
  })
  async function copy(text) {
    try {
      await navigator.clipboard.writeText(text)
      toast('已复制')
    } catch {
      toast('请允许浏览器访问剪贴板')
    }
  }
  const count = items.reduce((n, x) => n + x.tasks.filter((t) => !t.done).length, 0)
  const list = items.filter(
    (x) =>
      (page !== '我的收藏' || x.star) &&
      (page !== '待办事项' || x.tasks.length) &&
      [
        x.title,
        x.summary,
        x.notes,
        ...x.rows.flatMap((r) => [r.speaker, r.text]),
        ...x.tasks.map((t) => t.text),
      ]
        .join(' ')
        .toLowerCase()
        .includes(query.toLowerCase()),
  )
  function exportFile(ext, file) {
    download(m.title + '.' + ext, file)
    close()
  }
  const handlers = { m, seek, time, playing, edit, patch, open, copy, tab, setTab, run, job }
  return (
    <div
      className={'app ' + (mobile ? 'expanded ' : '') + (mobile === null ? 'collapsed' : '')}
      onDragOver={(e) => {
        e.preventDefault()
        if (!modal && !job) drop(true)
      }}
      onDrop={(e) => {
        e.preventDefault()
        drop(false)
        if (!modal && !job) add(e.dataTransfer.files[0])
      }}
    >
      {drag && (
        <div className="drop" onDragLeave={() => drop(false)}>
          松开以导入录音
        </div>
      )}
      <div className="scrim" onClick={() => setMobile(false)} />
      <aside>
        <div className="brand">
          <img src="./icon.svg" alt="" />
          声笺<span>VoiceMinutes</span>
        </div>
        <div className="create">
          <button
            className="primary"
            disabled={!!job}
            onClick={() => {
              player.current?.pause()
              open('record')
              setMobile(false)
            }}
          >
            <Mic />
            立即录音
          </button>
          <button className="outline" disabled={!!job} onClick={() => input.current.click()}>
            <Upload />
            导入录音
          </button>
          <input
            hidden
            ref={input}
            type="file"
            accept="audio/*,.m4a,.wav,.aac,.mp3,.flac,.webm"
            onChange={(e) => {
              add(e.target.files[0])
              e.target.value = ''
            }}
          />
        </div>
        <nav>
          <button onClick={find}>
            <Search />
            搜索会议<kbd>Ctrl K</kbd>
          </button>
          {[
            [LibraryBig, '全部会议'],
            [Star, '我的收藏'],
            [ListChecks, '待办事项'],
          ].map(([Icon, label]) => (
            <button key={label} className={page === label ? 'active' : ''} onClick={() => go(label)}>
              <Icon />
              {label}
              {label === '待办事项' && count > 0 && <small>{count}</small>}
            </button>
          ))}
        </nav>
        <div className="recent">
          <div className="caption">最近会议</div>
          {items.slice(0, 8).map((x) => (
            <button
              key={x.id}
              className={selected === x.id ? 'active' : ''}
              onClick={() => go('', x.id)}
            >
              {selected === x.id ? <AudioLines /> : <FileAudio2 />}
              <span>{x.title}</span>
            </button>
          ))}
        </div>
        <div className="landscape"></div>
        <button
          className="settings"
          onClick={() => {
            open('settings')
            setMobile(false)
          }}
        >
          <Gear />
          设置
          <ChevronRight size={15} />
        </button>
      </aside>
      <main>
        <header>
          <button
            title="切换侧栏"
            onClick={() =>
              setMobile(
                matchMedia('(max-width: 1050px)').matches ? !mobile : mobile === null ? false : null,
              )
            }
          >
            <PanelLeft />
          </button>
          <i />
          <button onClick={() => go('全部会议')}>会议库</button>
          <ChevronRight size={15} />
          <span>{m ? '会议详情' : page}</span>
          <div className="grow" />
          {m && (
            <>
              <span className="saved">
                <HardDrive size={15} />
                {saved || (m.sample ? '本地示例' : '已保存到本机')}
              </span>
              <i />
              <button onClick={() => patch({ star: !m.star })} title={m.star ? '取消收藏' : '收藏会议'}>
                {m.star ? <Star className="gold" fill="currentColor" /> : <Star />}
              </button>
              <button className="outline small" onClick={() => open('export')}>
                <Download />
                导出
                <ChevronDown size={13} />
              </button>
              <button title="更多操作" onClick={() => open('more')}>
                <Ellipsis />
              </button>
            </>
          )}
        </header>
        {job && (
          <div role="status" className="job">
            {job}
            {abort.current && <button onClick={() => abort.current.abort()}>停止等待</button>}
          </div>
        )}
        {m ? (
          <div className="workspace" key={m.id}>
            <div className="title">
              <h1 onDoubleClick={() => edit('title')}>{m.title}</h1>
              {m.sample && <small title="虚构内容，合成语音">示例</small>}
              <button title="重命名" onClick={() => edit('title')}>
                <SquarePen size={16} />
              </button>
            </div>
            <div className="meta">
              <CalendarDays />
              {date(m.date)}
              <i />
              <Clock3 />
              {clock(m.duration)}
              <i />
              <UsersRound />
              {new Set(m.rows.map((r) => r.speaker)).size || '未识别'}
              {m.rows.length ? ' 位发言人' : ''}
            </div>
            <Player
              {...{ m, player, blob, time, setTime, seek, playing, setPlaying, play, toggleMark }}
            />
            <div className="switch">
              <button className={!side ? 'on' : ''} onClick={() => setSide(false)}>
                逐字稿
              </button>
              <button className={side ? 'on' : ''} onClick={() => setSide(true)}>
                纪要与笔记
              </button>
            </div>
            <div
              className={'panels ' + (side ? 'right' : 'left')}
              style={{ '--split': 'clamp(360px,calc(' + split + '% - 10px),100% - 380px)' }}
            >
              <Transcript {...handlers} />
              <div
                className="divider"
                role="separator"
                aria-label="调整逐字稿宽度"
                aria-orientation="vertical"
                aria-valuemin={38}
                aria-valuemax={62}
                aria-valuenow={split}
                tabIndex={0}
                title="拖动调整，双击复位"
                onDoubleClick={() => resize(50)}
                onPointerDown={(e) => e.currentTarget.setPointerCapture(e.pointerId)}
                onPointerMove={(e) => {
                  if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                    const r = e.currentTarget.parentElement.getBoundingClientRect()
                    move((100 * (e.clientX - r.left)) / r.width)
                  }
                }}
                onKeyDown={(e) => {
                  if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
                    e.stopPropagation()
                    move(split + (e.key === 'ArrowLeft' ? -3 : 3))
                  }
                }}
              />
              <Notes {...handlers} />
            </div>
          </div>
        ) : (
          <div className="library">
            <h1>{page}</h1>
            <div className="search">
              <Search />
              <input
                id="search"
                placeholder="搜索标题、发言人、逐字稿或笔记"
                value={query}
                onChange={(e) => search(e.target.value)}
              />
            </div>
            {list.map((x) => (
              <div key={x.id}>
                <button className="record" onClick={() => go('', x.id)}>
                  <FileAudio2 />
                  <strong>{x.title}</strong>
                  {x.sample && <small>示例</small>}
                  <span className="grow" />
                  {date(x.date)}　{clock(x.duration)}
                  <ChevronRight />
                </button>
                {page === '待办事项' &&
                  x.tasks.map((t, i) => (
                    <label key={i} className="task">
                      <input
                        type="checkbox"
                        checked={!!t.done}
                        onChange={() =>
                          patch(
                            { tasks: x.tasks.map((v, j) => (i === j ? { ...v, done: !v.done } : v)) },
                            x.id,
                          )
                        }
                      />
                      {t.text}　{t.owner} {t.due}
                    </label>
                  ))}
              </div>
            ))}
            {!list.length && (
              <div className="empty">
                {page === '全部会议' && !query ? '拖入音频文件或从侧栏开始录音' : '暂无匹配记录'}
              </div>
            )}
          </div>
        )}
      </main>
      {modal === 'edit' && <Editor {...target} {...{ m, patch, close }} />}
      {modal === 'record' && <Recorder finish={add} cancel={close} />}
      {modal === 'settings' && <Settings {...{ config, configure, close }} />}
      {modal === 'export' && (
        <Modal title="导出到本机" close={close}>
          <div className="options">
            <button onClick={() => exportFile('md', minutes(m) + '\n\n## 逐字稿\n\n' + transcript(m))}>
              <FileText />
              完整会议 · Markdown
            </button>
            <button onClick={() => exportFile('txt', transcript(m))} disabled={!m.rows.length}>
              <FileText />
              逐字稿 · TXT
            </button>
            <button onClick={() => exportFile('srt', srt(m))} disabled={!m.rows.length}>
              <FileText />
              字幕 · SRT
            </button>
            <button
              disabled={!blob}
              onClick={() =>
                exportFile(
                  m.filename?.split('.').pop() ||
                    (m.sample
                      ? 'mp3'
                      : blob.type.includes('mp4')
                        ? 'm4a'
                        : blob.type.includes('ogg')
                          ? 'ogg'
                          : 'webm'),
                  blob,
                )
              }
            >
              <Headphones />
              原始录音
            </button>
          </div>
        </Modal>
      )}
      {modal === 'more' && (
        <Modal title="会议操作" close={close}>
          <div className="options">
            <button onClick={() => edit('title')}>
              <SquarePen />
              重命名
            </button>
            <button disabled={!!job} onClick={run}>
              <AudioLines />
              {m.rows.length ? '重新生成纪要' : m.task ? '继续转写' : '转写并生成纪要'}
            </button>
            <button className="danger" disabled={!!job} onClick={() => open('delete')}>
              <Trash2 />
              删除会议
            </button>
          </div>
        </Modal>
      )}
      {modal === 'delete' && (
        <Modal title="删除这场会议？" close={close}>
          <p>将从此浏览器删除「{m.title}」及其录音、笔记和纪要。此操作无法撤销。</p>
          <div className="actions">
            <button onClick={close}>取消</button>
            <button
              className="outline danger"
              onClick={async () => {
                if (
                  await write(
                    items.filter((x) => x.id !== m.id),
                    m.id,
                  )
                )
                  go('全部会议')
              }}
            >
              确认删除
            </button>
          </div>
        </Modal>
      )}
      {modal === 'confirm' && (
        <Modal title="确认云端处理" close={close}>
          <p>
            {m.rows.length
              ? '将把逐字稿发送至百炼，成功后会替换现有纪要和待办。'
              : m.task
                ? '继续查询已提交的百炼任务并生成纪要。'
                : '将录音转换为' +
                  (m.duration >= compressionThreshold ? '单声道 MP3' : '单声道 WAV') +
                  '，上传至北京百炼临时存储，转写后发送逐字稿生成纪要。原件保留在浏览器。'}
          </p>
          <p>百炼密钥和本次请求内容会经过{relay}转发。请保持此页打开。</p>
          <p>
            纪要模型 {config.model}。参考费用约 ¥
            {(
              (m.duration / 60) *
              ((m.rows.length || m.task ? 0 : 0.001461) +
                (config.model === 'qwen-plus' ? 0.0026 : 0.00105))
            ).toFixed(3)}
            ，以实际账单为准。请确认已取得参会人授权。
          </p>
          <div className="actions">
            <button onClick={close}>取消</button>
            <button className="primary" onClick={process}>
              同意并开始
            </button>
          </div>
        </Modal>
      )}
      {modal === 'offline' && (
        <Modal title="当前为离线版" close={close}>
          <p>
            使用百炼需打开已部署的网页版或启动本机服务。不同网址的浏览器数据相互独立，切换前请先导出录音。
          </p>
        </Modal>
      )}
      {message && (
        <div role="status" className="toast">
          {message}
        </div>
      )}
    </div>
  )
}
createRoot(document.getElementById('root')).render(<App />)
