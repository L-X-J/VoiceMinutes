import { offline, relay } from './environment'
import React, { useRef, useState, useEffect } from 'react'
import { Mic, Pause, Play, Square, Flag, X, AlertTriangle, Download, Trash2 } from 'lucide-react'
import { clock } from './data'

export function Modal({ title, close, children }) {
  const ref = useRef()
  useEffect(() => {
    const d = ref.current
    d.showModal()
    return () => d.close()
  }, [])
  return (
    <dialog
      ref={ref}
      onCancel={(e) => {
        e.preventDefault()
        close?.()
      }}
      onClick={(e) => {
        if (e.target === ref.current) close?.()
      }}
    >
      <div className="box">
        <div className="dialogTitle">
          <h2>{title}</h2>
          {close && (
            <button onClick={close} title="关闭">
              <X />
            </button>
          )}
        </div>
        {children}
      </div>
    </dialog>
  )
}
export function Recorder({ finish, cancel }) {
  const rec = useRef(),
    start = useRef(),
    elapsed = useRef(0),
    marks = useRef([]),
    name = useRef()
  const [mode, set] = useState('ready'),
    [time, show] = useState(0),
    [error, warn] = useState(''),
    [backup, keep] = useState()
  const now = () =>
    elapsed.current +
    (rec.current?.state === 'recording' ? (performance.now() - start.current) / 1000 : 0)
  useEffect(() => {
    const id = setInterval(() => {
      if (rec.current?.state === 'recording') show(now())
    }, 250)
    return () => {
      clearInterval(id)
      rec.current?.stream.getTracks().forEach((t) => t.stop())
    }
  }, [])
  async function begin() {
    set('loading')
    let stream
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: true })
      const r = (rec.current = new MediaRecorder(stream))
      const chunks = []
      r.ondataavailable = (e) => {
        if (e.data.size) chunks.push(e.data)
      }
      r.onstop = async () => {
        stream.getTracks().forEach((t) => t.stop())
        const blob = new Blob(chunks, { type: r.mimeType || chunks[0]?.type || 'audio/webm' })
        set('saving')
        if (!blob.size) {
          warn('没有采集到声音数据')
          set('ready')
          return
        }
        if (
          !(await finish(
            blob,
            name.current.value.trim() || '新录音',
            marks.current,
            elapsed.current || time,
          ))
        ) {
          keep(blob)
          set('backup')
        }
      }
      r.onerror = () => warn('录音中断，正在尝试保存已录部分')
      start.current = performance.now()
      r.start(1000)
      set('recording')
    } catch {
      stream?.getTracks().forEach((t) => t.stop())
      set('ready')
      warn('无法使用麦克风，请检查浏览器权限，并在本机地址或 HTTPS 下打开。')
    }
  }
  function pause() {
    if (mode === 'recording') {
      elapsed.current = now()
      rec.current.pause()
      set('paused')
    } else {
      start.current = performance.now()
      rec.current.resume()
      set('recording')
    }
  }
  return (
    <Modal title="现场录音" close={['ready', 'backup'].includes(mode) ? cancel : null}>
      <input placeholder="录音名称" aria-label="录音名称" ref={name} />
      <div className="timer">{clock(time)}</div>
      <p>
        {mode === 'ready'
          ? '请先取得参会人同意。录音期间请保持此页打开，锁屏或休眠可能中断录音。'
          : mode === 'loading'
            ? '请允许访问麦克风'
            : mode === 'saving'
              ? '正在保存'
              : mode === 'backup'
                ? '存储失败，请立即下载录音。'
                : (mode === 'paused' ? '已暂停' : '录音中') +
                  ' · 已标记 ' +
                  marks.current.length +
                  ' 处'}
      </p>
      {error && <p className="danger">{error}</p>}
      <div className="row center">
        {mode === 'ready' ? (
          <button className="primary" onClick={begin}>
            <Mic />
            开始录音
          </button>
        ) : backup ? (
          <a href={URL.createObjectURL(backup)} download="录音">
            下载录音
          </a>
        ) : (
          ['recording', 'paused'].includes(mode) && (
            <>
              <button className="outline" onClick={pause}>
                {mode === 'paused' ? (
                  <>
                    <Play />
                    继续
                  </>
                ) : (
                  <>
                    <Pause />
                    暂停
                  </>
                )}
              </button>
              <button
                className="outline"
                onClick={() => {
                  marks.current.push(now())
                  show(now())
                }}
                disabled={mode === 'paused'}
              >
                <Flag />
                标记
              </button>
              <button
                className="primary"
                onClick={() => {
                  elapsed.current = now()
                  rec.current.stop()
                  set('saving')
                }}
              >
                <Square />
                结束并保存
              </button>
            </>
          )
        )}
      </div>
    </Modal>
  )
}
export function Editor({ kind, row = {}, m, patch, close }) {
  const labels = { title: '会议名称', text: '编辑原文', speaker: '修改发言人', task: '待办事项' }
  function commit(e) {
    e.preventDefault()
    const { value, owner, due } = Object.fromEntries(new FormData(e.target))
    if (!value.trim()) return
    const v = value.trim()
    if (kind === 'title') patch({ title: v })
    if (kind === 'speaker')
      patch({
        rows: m.rows.map((r) => (r.speaker === row.speaker ? { ...r, speaker: v } : r)),
        tasks: m.tasks.map((t) => (t.owner === row.speaker ? { ...t, owner: v } : t)),
      })
    if (kind === 'text') patch({ rows: m.rows.map((r, i) => (i === row.i ? { ...r, text: v } : r)) })
    if (kind === 'task') {
      const list = m.tasks.slice()
      list[row.i ?? list.length] = { ...list[row.i], text: v, owner, due }
      patch({ tasks: list })
    }
    close()
  }
  return (
    <Modal title={labels[kind]} close={close}>
      <form onSubmit={commit}>
        {kind === 'text' ? (
          <textarea name="value" required autoFocus defaultValue={row.text} />
        ) : (
          <input
            required
            name="value"
            placeholder={labels[kind]}
            maxLength={kind === 'speaker' ? 20 : 128}
            autoFocus
            defaultValue={kind === 'title' ? m.title : kind === 'speaker' ? row.speaker : row.text}
          />
        )}
        {kind === 'speaker' && (
          <p>替换本场全部同名发言人，输入已有姓名可合并。已有纪要正文不会自动更新。</p>
        )}
        {kind === 'task' && (
          <div className="row">
            <input placeholder="负责人" name="owner" defaultValue={row.owner} />
            <input placeholder="截止日期" name="due" defaultValue={row.due} />
          </div>
        )}
        <div className="actions">
          {kind === 'task' && row.i != null && (
            <button
              type="button"
              className="danger"
              onClick={() => {
                patch({ tasks: m.tasks.filter((_, i) => i !== row.i) })
                close()
              }}
            >
              <Trash2 />
              删除
            </button>
          )}
          <button className="primary">保存</button>
        </div>
      </form>
    </Modal>
  )
}
export function Settings({ config, configure, close }) {
  return (
    <Modal title="设置" close={close}>
      <form
        onSubmit={(e) => {
          e.preventDefault()
          const d = Object.fromEntries(new FormData(e.target))
          configure({ ...d, key: d.key.trim(), workspace: d.workspace.trim() })
          close()
        }}
      >
        <label>
          北京百炼 API Key
          <input
            name="key"
            type="password"
            autoComplete="off"
            placeholder="仅保留在本页内存中"
            defaultValue={config.key}
          />
        </label>
        <label>
          业务空间 ID（选填）
          <input name="workspace" placeholder="使用公共接入点时留空" defaultValue={config.workspace} />
        </label>
        <label>
          整场转写 · 最长 2 小时
          <input readOnly value="qwen-audio-3.1-asr-flash-filetrans" />
        </label>
        <label>
          纪要模型
          <select name="model" defaultValue={config.model}>
            <option>qwen-plus</option>
            <option>qwen-flash</option>
          </select>
        </label>
        <p>
          录音与文本保存在此浏览器，未额外加密。清除站点数据会删除记录，请及时导出。
          {offline ? (
            '离线版不支持云端处理。'
          ) : (
            <>
              确认云端处理后，{relay}会转发密钥和请求内容至百炼，应用不在服务器保存这些数据。
              <br />
              <a href="./licenses.txt" target="_blank" rel="noreferrer">
                LAME 及第三方许可
              </a>
            </>
          )}
        </p>
        <div className="actions">
          <button className="primary">保存设置</button>
        </div>
      </form>
    </Modal>
  )
}
