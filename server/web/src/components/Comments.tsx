import { useEffect, useRef, useState } from 'react';
import { Check, Download, File as FileIcon, LoaderCircle, MessageSquare, Mic, Paperclip, Send, Trash2, X } from 'lucide-react';
import { createPortal } from 'react-dom';
import { api } from '../api';
import { hashOf, isAudio, isImage, MAX_FILE_BYTES, mimeOf, RECORDINGS, recordingTime, voiceNoteName } from '../lib/files';
import { formatBytes } from '../lib/people';
import { useAuth } from '../state/auth';
import { useData } from '../state/data';
import { useToast } from '../state/toast';
import type { Attachment, Comment, Task } from '../types';

const says = (e: unknown, otherwise: string) => (e instanceof Error ? e.message : otherwise);

/* ---------------------------------------------------------------- files */

/** The bytes of a file as an address the page can show; let go again when the file leaves the screen. */
function useFile(a: Attachment, wanted: boolean) {
  const [url, setUrl] = useState('');
  const [failed, setFailed] = useState('');
  useEffect(() => {
    if (!wanted) return;
    let made = '';
    let alive = true;
    api
      .file(a.hash)
      .then((data) => {
        if (!alive) return;
        made = URL.createObjectURL(new Blob([data], { type: a.mime_type }));
        setUrl(made);
      })
      .catch((e: unknown) => alive && setFailed(says(e, 'Could not load the file.')));
    return () => {
      alive = false;
      if (made) URL.revokeObjectURL(made);
    };
  }, [a.hash, a.mime_type, wanted]);
  return { url, failed };
}

/** Saves a file to the computer. Files are never opened in the page itself, whatever they hold. */
async function save(a: Attachment) {
  const url = URL.createObjectURL(new Blob([await api.file(a.hash)], { type: 'application/octet-stream' }));
  const link = document.createElement('a');
  link.href = url;
  link.download = a.file_name;
  link.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 10000);
}

function FileChip({ file, note }: { file: Attachment; note?: string }) {
  const { error } = useToast();
  const [busy, setBusy] = useState(false);
  return (
    <button
      className="file-chip"
      disabled={busy}
      title={`Download ${file.file_name}`}
      onClick={() => {
        setBusy(true);
        void save(file)
          .catch((e: unknown) => error(says(e, 'Could not download the file.')))
          .finally(() => setBusy(false));
      }}
    >
      {busy ? <LoaderCircle size={16} className="spin" /> : <FileIcon size={16} />}
      <span>{file.file_name}</span>
      <small>{note ?? formatBytes(file.size_bytes)}</small>
      <Download size={14} />
    </button>
  );
}

function Picture({ file }: { file: Attachment }) {
  const { url, failed } = useFile(file, true);
  const [large, setLarge] = useState(false);
  useEffect(() => {
    if (!large) return;
    const on = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return;
      e.stopPropagation();
      setLarge(false);
    };
    window.addEventListener('keydown', on, true);
    return () => window.removeEventListener('keydown', on, true);
  }, [large]);
  if (failed) return <FileChip file={file} note="not on the server yet" />;
  return (
    <>
      <button className="thumb" aria-label={`Open ${file.file_name}`} onClick={() => url && setLarge(true)}>
        {url && <img src={url} alt={file.file_name} />}
      </button>
      {large &&
        createPortal(
          <div className="lightbox" role="dialog" aria-label={file.file_name} onClick={() => setLarge(false)}>
            <img src={url} alt={file.file_name} />
            <div className="lightbox-bar" onClick={(e) => e.stopPropagation()}>
              <FileChip file={file} />
              <button className="icon-btn" aria-label="Close" onClick={() => setLarge(false)}>
                <X size={18} />
              </button>
            </div>
          </div>,
          document.body,
        )}
    </>
  );
}

function Sound({ file }: { file: Attachment }) {
  const { url, failed } = useFile(file, true);
  const [silent, setSilent] = useState(false); // this browser cannot play it
  if (failed || silent) return <FileChip file={file} note={failed ? 'not on the server yet' : undefined} />;
  return <audio controls src={url || undefined} aria-label={file.file_name} onError={() => url && setSilent(true)} />;
}

const FileView = ({ file }: { file: Attachment }) => (isImage(file) ? <Picture file={file} /> : isAudio(file) ? <Sound file={file} /> : <FileChip file={file} />);

/* ---------------------------------------------------------------- recording */

interface Recording {
  stop: () => void;
  /** Throws the recording away. */
  discard: () => void;
}

function useRecorder(onDone: (file: File) => void) {
  const { error } = useToast();
  const [seconds, setSeconds] = useState<number | null>(null);
  const current = useRef<Recording | null>(null);
  const starting = useRef(false);
  const done = useRef(onDone);
  done.current = onDone;
  const gone = useRef(false);

  useEffect(() => {
    gone.current = false;
    return () => {
      gone.current = true;
      current.current?.discard(); // the task was closed: the microphone must not stay on
    };
  }, []);

  async function start() {
    if (starting.current || current.current) return;
    const kind = typeof MediaRecorder === 'undefined' || !navigator.mediaDevices ? undefined : RECORDINGS.find(([t]) => MediaRecorder.isTypeSupported(t));
    if (!kind) return error('This browser cannot record here. Recording needs a secure (https) address.');
    starting.current = true;
    let stream: MediaStream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    } catch (e) {
      starting.current = false;
      const none = e instanceof DOMException && e.name === 'NotFoundError';
      return error(none ? 'No microphone was found.' : 'Allow the microphone for this page to record a voice note.');
    }
    starting.current = false;
    const quiet = () => stream.getTracks().forEach((t) => t.stop());
    if (gone.current) return quiet();
    const [type, ending] = kind;
    const recorder = new MediaRecorder(stream, { mimeType: type, audioBitsPerSecond: 64000 });
    const parts: Blob[] = [];
    let keep = true;
    const begun = new Date();
    const clock = window.setInterval(() => setSeconds(Math.floor((Date.now() - begun.getTime()) / 1000)), 250);
    recorder.ondataavailable = (e) => parts.push(e.data);
    recorder.onstop = () => {
      window.clearInterval(clock);
      quiet();
      current.current = null;
      if (gone.current) return;
      setSeconds(null);
      const file = new File(parts, voiceNoteName(begun, ending), { type: type.split(';')[0] });
      if (keep && file.size) done.current(file);
    };
    current.current = {
      stop: () => recorder.state !== 'inactive' && recorder.stop(),
      discard: () => {
        keep = false;
        if (recorder.state !== 'inactive') recorder.stop();
      },
    };
    recorder.start(1000);
    setSeconds(0);
  }

  return { seconds, start, stop: () => current.current?.stop(), discard: () => current.current?.discard() };
}

/* ---------------------------------------------------------------- the comments of a task */

export function Comments({ task }: { task: Task }) {
  const { me, personName, canEdit, tasks } = useData();
  const { userName } = useAuth();
  const { error, toast } = useToast();
  const id = task.id;
  const mayWrite = canEdit(task.project_id);
  const [comments, setComments] = useState<Comment[] | null>(null);
  const [draft, setDraft] = useState('');
  const [sending, setSending] = useState('');
  const [removing, setRemoving] = useState('');
  const picker = useRef<HTMLInputElement>(null);

  // Asked again with every refresh of the tasks, so another member's comment shows up while the task is open.
  useEffect(() => {
    let alive = true;
    api
      .comments(id)
      .then((c) => alive && setComments(c))
      .catch(() => alive && setComments((had) => had ?? []));
    return () => {
      alive = false;
    };
  }, [id, tasks]);

  const add = (c: Comment) => setComments((all) => [...(all ?? []).filter((x) => x.id !== c.id), c]);

  async function post() {
    const text = draft.trim();
    if (!text) return;
    setDraft('');
    try {
      add(await api.createComment(id, text));
    } catch (e) {
      setDraft(text);
      error(says(e, 'Could not post the comment.'));
    }
  }

  /** Uploads a file and puts it in a comment of its own, named after it unless [text] says something else. */
  async function attach(file: File, text?: string): Promise<boolean> {
    if (file.size > MAX_FILE_BYTES) {
      error(`${file.name}: files are limited to 100 MB.`);
      return false;
    }
    setSending(file.name);
    try {
      const data = await file.arrayBuffer();
      const hash = await hashOf(data);
      await api.uploadFile(hash, new Blob([data]));
      add(await api.createComment(id, text ?? file.name, { file_name: file.name, mime_type: mimeOf(file), hash }));
      return true;
    } catch (e) {
      error(`${file.name}: ${says(e, 'could not be attached.')}`);
      return false;
    } finally {
      setSending('');
    }
  }

  async function attachAll(files: File[]) {
    let text = draft.trim() || undefined; // what was typed goes with the first file
    for (const f of files) {
      if ((await attach(f, text)) && text) {
        text = undefined;
        setDraft('');
      }
    }
  }

  const voice = useRecorder((file) => {
    void attach(file, 'Voice note').then((ok) => {
      // Nothing recorded is lost when the upload fails: it goes to the computer instead.
      if (ok) return;
      const url = URL.createObjectURL(file);
      const link = Object.assign(document.createElement('a'), { href: url, download: file.name });
      link.click();
      window.setTimeout(() => URL.revokeObjectURL(url), 10000);
      toast('The voice note was saved to your downloads instead.');
    });
  });

  async function remove(c: Comment) {
    if (removing !== c.id) return setRemoving(c.id);
    setRemoving('');
    try {
      await api.deleteComment(c.id);
      setComments((all) => (all ?? []).filter((x) => x.id !== c.id));
    } catch (e) {
      error(says(e, 'Could not delete the comment.'));
    }
  }

  return (
    <>
      <div className="section-title">
        <MessageSquare size={15} /> Comments <span className="n">{comments?.length || ''}</span>
      </div>
      {comments?.map((c) => {
        const who = personName(c.author_id ?? me) || 'You';
        const named = c.attachments.some((a) => a.file_name === c.content && !isImage(a)); // the file says its own name
        return (
          <div key={c.id} className="comment">
            <span className="avatar">{((who === 'You' && userName.trim()) || who)[0].toUpperCase()}</span>
            <div className="bubble">
              <div className="comment-head">
                {who !== 'You' && <strong>{who}</strong>}
                <time>{new Date(c.posted_at).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}</time>
                {mayWrite && (
                  <button className={`comment-del ${removing === c.id ? 'sure' : ''}`} aria-label="Delete comment" title="Delete comment" onClick={() => void remove(c)} onBlur={() => setRemoving('')}>
                    {removing === c.id ? 'Delete?' : <Trash2 size={13} />}
                  </button>
                )}
              </div>
              {!named && <div>{c.content}</div>}
              {c.attachments.length > 0 && (
                <div className="files">
                  {c.attachments.map((a) => (
                    <FileView key={a.id} file={a} />
                  ))}
                </div>
              )}
            </div>
          </div>
        );
      })}
      {sending && (
        <div className="sending" role="status">
          <LoaderCircle size={15} className="spin" /> Attaching {sending}…
        </div>
      )}
      {mayWrite &&
        (voice.seconds !== null ? (
          <div className="recording">
            <button className="icon-btn" aria-label="Discard the recording" title="Discard" onClick={voice.discard}>
              <Trash2 size={16} />
            </button>
            <span className="rec-dot" />
            <span role="timer">Recording {recordingTime(voice.seconds)}</span>
            <button className="btn btn-primary" onClick={voice.stop}>
              <Check size={15} /> Stop and attach
            </button>
          </div>
        ) : (
          <div className="composer-comment">
            <div className="comment-box">
              <textarea
                value={draft}
                rows={1}
                placeholder="Write a comment"
                aria-label="Write a comment"
                maxLength={5000}
                onChange={(e) => setDraft(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
                    e.preventDefault();
                    void post();
                  }
                }}
                onPaste={(e) => {
                  if (!e.clipboardData.files.length || sending) return;
                  e.preventDefault();
                  void attachAll([...e.clipboardData.files]);
                }}
              />
              <button className="icon-btn" aria-label="Attach a file" title="Attach a file" disabled={!!sending} onClick={() => picker.current?.click()}>
                <Paperclip size={17} />
              </button>
              <button className="icon-btn" aria-label="Record a voice note" title="Record a voice note" disabled={!!sending} onClick={() => void voice.start()}>
                <Mic size={17} />
              </button>
            </div>
            <input
              ref={picker}
              type="file"
              multiple
              hidden
              onChange={(e) => {
                const files = [...(e.target.files ?? [])];
                e.target.value = '';
                void attachAll(files);
              }}
            />
            <button className="btn btn-primary" aria-label="Post comment" disabled={!draft.trim()} onClick={() => void post()}>
              <Send size={15} />
            </button>
          </div>
        ))}
    </>
  );
}
