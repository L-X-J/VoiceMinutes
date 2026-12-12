import React, { useState, useEffect, useRef } from 'react'
import { Play, Pause, Volume2, VolumeX, RotateCcw, RotateCw, Flag, ChevronDown } from 'lucide-react'
import { clock } from './data'
import { decode, peaks } from './audio'

function Wave({ blob, m, time, seek, toggleMark }) {
  const el = useRef(),
    [bars, setBars] = useState([]),
    [width, setWidth] = useState(600)
  useEffect(() => {
    const obs = new ResizeObserver(([entry]) => setWidth(entry.contentRect.width))
    obs.observe(el.current)
    return () => obs.disconnect()
  }, [])
  useEffect(() => {
    let stale = false
    if (blob && m.duration < 1200 && blob.size < 80000000)
      decode(blob)
        .then((buf) => {
          if (!stale) setBars(peaks(buf))
        })
        .catch(() => {})
    return () => {
      stale = true
    }
  }, [blob])
  const count = Math.max(1, Math.floor(width / 4)),
    progress = time / m.duration
  const [hover, setHover] = useState()
  function position(e) {
    const rect = el.current.getBoundingClientRect()
    return Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width))
  }
  return (
    <div className="wave" ref={el}>
      <div className="bars" aria-hidden>
        {Array.from({ length: count }, (_, i) => {
          const start = Math.floor((i * bars.length) / count)
          const h = bars.length ? bars[start] : 0
          return (
            <i
              key={i}
              className={i / count < progress ? 'past' : ''}
              style={{ height: (bars.length ? Math.max(7, Math.pow(h, 1.6) * 100) : 12) + '%' }}
            />
          )
        })}
      </div>
      <div className="needle" style={{ left: 100 * progress + '%' }} />
      <div
        className="scrub"
        role="slider"
        tabIndex={0}
        aria-label="播放位置"
        aria-valuenow={Math.floor(time)}
        aria-valuemin="0"
        aria-valuemax={Math.ceil(m.duration)}
        onKeyDown={(e) => {
          if (['ArrowLeft', 'ArrowRight'].includes(e.key)) {
            e.preventDefault()
            e.stopPropagation()
            seek(time + (e.key === 'ArrowLeft' ? -5 : 5))
          }
        }}
        onPointerDown={(e) => {
          e.currentTarget.setPointerCapture(e.pointerId)
          seek(position(e) * m.duration)
        }}
        onPointerMove={(e) => {
          setHover(position(e))
          if (e.currentTarget.hasPointerCapture(e.pointerId)) seek(position(e) * m.duration)
        }}
        onPointerLeave={() => setHover(null)}
      />
      {hover != null && (
        <small className="hover" style={{ left: hover * 100 + '%' }}>
          {clock(hover * m.duration)}
        </small>
      )}
      {m.marks.map((t) => (
        <button
          key={t}
          className="flag"
          style={{ left: (t / m.duration) * 100 + '%' }}
          title={'回听重点 ' + clock(t)}
          onClick={() => seek(t, true)}
        >
          <Flag size={13} fill="currentColor" />
        </button>
      ))}
    </div>
  )
}
export default function Player({
  m,
  blob,
  player,
  time,
  setTime,
  seek,
  playing,
  setPlaying,
  play,
  toggleMark,
}) {
  const [speed, setSpeed] = useState(1),
    [muted, setMuted] = useState(false)
  useEffect(() => {
    if (!blob) return
    const el = player.current,
      url = URL.createObjectURL(blob)
    el.src = url
    el.onloadedmetadata = () => {
      el.currentTime = m.resume || 0
    }
    return () => {
      el.pause()
      el.removeAttribute('src')
      el.load()
      URL.revokeObjectURL(url)
    }
  }, [blob])
  const marked = m.marks.some((x) => Math.abs(x - time) < 0.6)
  return (
    <div className="player">
      <audio
        ref={player}
        onTimeUpdate={(e) => setTime(e.target.currentTime)}
        onPlay={() => setPlaying(true)}
        onPause={() => setPlaying(false)}
      />
      <div className="transport">
        <button className="skip" title="后退 10 秒" onClick={() => seek(time - 10)}>
          <RotateCcw />
          <b>10</b>
        </button>
        <button className="play" disabled={!blob} title={playing ? '暂停' : '播放'} onClick={play}>
          {playing ? <Pause fill="currentColor" /> : <Play fill="currentColor" />}
        </button>
        <button className="skip" title="前进 10 秒" onClick={() => seek(time + 10)}>
          <RotateCw />
          <b>10</b>
        </button>
      </div>
      <div className="time">
        <strong>{clock(time)}</strong>
        <span>/</span>
        {clock(m.duration)}
      </div>
      <Wave {...{ m, blob, time, seek, toggleMark }} />
      <div className="audioTools">
        <button
          className={marked ? 'gold' : ''}
          title={marked ? '移除当前标记' : '标记重点'}
          onClick={toggleMark}
        >
          <Flag fill={marked ? 'currentColor' : 'none'} />
        </button>
        <label className="speed">
          {speed === 1 ? '1.0' : speed}×<ChevronDown size={13} />
          <select
            aria-label="播放速度"
            value={speed}
            onChange={(e) => {
              setSpeed(+e.target.value)
              player.current.playbackRate = +e.target.value
            }}
          >
            {[0.5, 0.75, 1, 1.25, 1.5, 1.75, 2].map((x) => (
              <option key={x} value={x}>
                {x}×
              </option>
            ))}
          </select>
        </label>
        <button
          title={muted ? '取消静音' : '静音'}
          onClick={() => {
            setMuted(!muted)
            player.current.muted = !muted
          }}
        >
          {muted ? <VolumeX /> : <Volume2 />}
        </button>
      </div>
    </div>
  )
}
