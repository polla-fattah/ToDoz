import { useCallback, useEffect, useRef, useState } from 'react';
import { Copy, Download, KeyRound, LogOut, Pencil, Plus, ShieldCheck, Trash2, UserPlus } from 'lucide-react';
import { api } from '../api';
import { PageHeader, Skeleton } from '../components/Page';
import {
  activeDevices,
  CODE_LIFETIMES,
  deleteConfirmed,
  formatBytes,
  lastActive,
  lastSeenText,
  serverAddress,
  type Person,
  type ServerStats,
} from '../lib/people';
import { useToast } from '../state/toast';

const nowSeconds = () => Math.floor(Date.now() / 1000);
// Where this page is served from is the address the apps connect to.
const address = serverAddress(window.location.origin);
const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`;

interface ShownCode {
  personId: string;
  code: string;
  minutes: number;
}

export function PeopleView() {
  const { toast, error } = useToast();
  const [people, setPeople] = useState<Person[] | null>(null);
  const [stats, setStats] = useState<ServerStats | null>(null);
  const [you, setYou] = useState('');
  const [newName, setNewName] = useState('');
  const [adding, setAdding] = useState(false);
  const [shown, setShown] = useState<ShownCode | null>(null);
  const [lifetime, setLifetime] = useState<number>(CODE_LIFETIMES[0].minutes);
  const [renaming, setRenaming] = useState<{ id: string; name: string } | null>(null);
  const [removing, setRemoving] = useState<Person | null>(null);
  const [typed, setTyped] = useState('');
  const [backingUp, setBackingUp] = useState(false);
  const dialog = useRef<HTMLDialogElement>(null);
  const cancelButton = useRef<HTMLButtonElement>(null);

  const load = useCallback(async () => {
    try {
      const r = await api.adminPeople();
      setPeople(r.people);
      setStats(r.server);
      setYou(r.you);
    } catch (e) {
      error(e instanceof Error ? e.message : 'Could not load the people');
    }
  }, [error]);

  useEffect(() => {
    void load();
  }, [load]);

  const fail = (e: unknown) => error(e instanceof Error ? e.message : 'That did not work');

  async function add(e: React.FormEvent) {
    e.preventDefault();
    if (!newName.trim() || adding) return;
    setAdding(true);
    try {
      const p = await api.adminAddPerson(newName.trim());
      setNewName('');
      toast(`${p.name} was added. Make a sign-in code for them below.`);
      await load();
    } catch (err) {
      fail(err);
    }
    setAdding(false);
  }

  async function makeCode(p: Person) {
    try {
      const r = await api.adminCode(p.id, lifetime);
      setShown({ personId: p.id, code: r.code, minutes: r.minutes });
    } catch (err) {
      fail(err);
    }
  }

  async function copy(text: string, done = 'Code copied') {
    try {
      await navigator.clipboard.writeText(text);
      toast(done);
    } catch {
      toast('Could not copy. Select the code and copy it by hand.', { kind: 'error' });
    }
  }

  async function signOutAll(p: Person) {
    if (!window.confirm(`Sign ${p.name} out everywhere? Their devices and browsers stop syncing until they sign in again with a new code. Their tasks are kept.`)) return;
    try {
      const r = await api.adminSignOutAll(p.id);
      toast(`${p.name} was signed out of ${plural(r.devices, 'device')} and ${plural(r.tokens, 'browser or token')}.`);
      setShown(null);
      await load();
    } catch (err) {
      fail(err);
    }
  }

  async function signOutDevice(p: Person, deviceId: string, name: string) {
    try {
      await api.adminSignOutDevice(p.id, deviceId);
      toast(`${name} was signed out.`);
      await load();
    } catch (err) {
      fail(err);
    }
  }

  async function signOutBrowser(p: Person, tokenId: string, name: string) {
    try {
      await api.adminSignOutBrowser(p.id, tokenId);
      toast(`${name} was signed out.`);
      await load();
    } catch (err) {
      fail(err);
    }
  }

  async function saveRename(e: React.FormEvent) {
    e.preventDefault();
    if (!renaming) return;
    try {
      await api.adminRename(renaming.id, renaming.name);
      setRenaming(null);
      await load();
    } catch (err) {
      fail(err);
    }
  }

  function askDelete(p: Person) {
    setRemoving(p);
    setTyped('');
    dialog.current?.showModal();
    cancelButton.current?.focus(); // the safe choice has focus, so a stray Enter does not delete anyone
  }

  async function confirmDelete(e: React.FormEvent) {
    e.preventDefault();
    if (!removing || !deleteConfirmed(typed, removing.name)) return;
    try {
      await api.adminDelete(removing.id, removing.name);
      toast(`${removing.name} and their tasks were deleted.`);
      dialog.current?.close();
      setRemoving(null);
      await load();
    } catch (err) {
      fail(err);
    }
  }

  async function backup() {
    setBackingUp(true);
    try {
      const { blob, filename } = await api.adminBackup();
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = filename;
      a.click();
      URL.revokeObjectURL(url);
      toast('Backup saved. It holds everyone’s tasks, so keep it somewhere safe.');
    } catch (err) {
      fail(err);
    }
    setBackingUp(false);
  }

  return (
    <div className="scroll">
      <div className="page people">
        <PageHeader
          title="People"
          sub="Run this server"
          actions={
            <button className="btn btn-sm" onClick={backup} disabled={backingUp} title="Download a copy of the whole database">
              <Download size={15} /> {backingUp ? 'Preparing…' : 'Back up everything'}
            </button>
          }
        />

        {!people || !stats ? (
          <Skeleton />
        ) : (
          <>
            <div className="stat-row">
              <Stat label="People" value={String(stats.people)} />
              <Stat label="Open tasks" value={String(stats.openTasks)} />
              <Stat label="Done tasks" value={String(stats.completedTasks)} />
              <Stat label="Signed-in devices" value={String(stats.activeDevices)} />
              <Stat label="Database" value={formatBytes(stats.databaseBytes)} />
              <Stat label="Attachments" value={formatBytes(stats.storageBytes)} />
            </div>

            {address && (
              <div className="address-box" role="note">
                <div>
                  <small>Server address (type this in ToDoz under Settings, Sync, with the sign-in code)</small>
                  <div className="address-text" aria-label="Server address">
                    {address}
                  </div>
                </div>
                <button className="btn btn-sm" onClick={() => copy(address, 'Address copied')}>
                  <Copy size={14} /> Copy
                </button>
              </div>
            )}

            <form className="add-person" onSubmit={add}>
              <input value={newName} onChange={(e) => setNewName(e.target.value)} placeholder="Add a person (their name)" maxLength={40} aria-label="Name of the new person" />
              <button className="btn btn-primary btn-sm" type="submit" disabled={!newName.trim() || adding}>
                <UserPlus size={15} /> Add
              </button>
            </form>
            <p className="people-note">
              Nobody can sign up on their own. Add a person, make them a one-time sign-in code, and give it to them. If they lose their phone or forget how to get in, make a new code. The apps and the web app have no passwords.
            </p>

            {people.map((p) => {
              const devices = activeDevices(p);
              const seen = lastActive(p);
              const mine = p.id === you;
              return (
                <section key={p.id} className="person" aria-label={p.name}>
                  <div className="person-head">
                    <span className="avatar">{p.name.slice(0, 1).toUpperCase()}</span>
                    {renaming?.id === p.id ? (
                      <form onSubmit={saveRename} className="rename">
                        <input autoFocus value={renaming.name} maxLength={40} onChange={(e) => setRenaming({ id: p.id, name: e.target.value })} aria-label="New name" />
                        <button className="btn btn-primary btn-sm" type="submit">
                          Save
                        </button>
                        <button className="btn btn-ghost btn-sm" type="button" onClick={() => setRenaming(null)}>
                          Cancel
                        </button>
                      </form>
                    ) : (
                      <strong className="person-name">{p.name}</strong>
                    )}
                    {p.isAdmin && (
                      <span className="pill">
                        <ShieldCheck size={13} /> Admin
                      </span>
                    )}
                    {mine && <span className="pill">You</span>}
                  </div>

                  <div className="meta person-meta">
                    <span className="chip">{plural(p.openTasks, 'open task')}</span>
                    <span className="chip">{p.completedTasks} done</span>
                    <span className="chip">{plural(devices.length, 'device')}</span>
                    {p.browsers.length > 0 && <span className="chip">{plural(p.browsers.length, 'browser')}</span>}
                    {p.storageBytes > 0 && <span className="chip">{formatBytes(p.storageBytes)} of files</span>}
                    <span className="chip">Last active: {lastSeenText(seen, nowSeconds())}</span>
                    <span className="chip">Added {new Date(p.createdAt * 1000).toLocaleDateString()}</span>
                  </div>

                  {(devices.length > 0 || p.browsers.length > 0) && (
                    <ul className="devices">
                      {devices.map((d) => (
                        <li key={d.id}>
                          <span>
                            {d.name} <small>· {lastSeenText(d.lastSeen, nowSeconds())}</small>
                          </span>
                          <button className="btn btn-ghost btn-sm" onClick={() => signOutDevice(p, d.id, d.name)} aria-label={`Sign ${d.name} out`}>
                            <LogOut size={14} /> Sign out
                          </button>
                        </li>
                      ))}
                      {p.browsers.map((b) => (
                        <li key={b.id}>
                          <span>
                            {b.name} <small>· {lastSeenText(b.lastSeen, nowSeconds())}</small>
                          </span>
                          <button className="btn btn-ghost btn-sm" onClick={() => signOutBrowser(p, b.id, b.name)} aria-label={`Sign ${b.name} out`}>
                            <LogOut size={14} /> Sign out
                          </button>
                        </li>
                      ))}
                    </ul>
                  )}

                  <div className="person-actions">
                    <select value={lifetime} onChange={(e) => setLifetime(Number(e.target.value))} aria-label="How long the code works">
                      {CODE_LIFETIMES.map((c) => (
                        <option key={c.minutes} value={c.minutes}>
                          Code works for {c.label}
                        </option>
                      ))}
                    </select>
                    <button className="btn btn-sm" onClick={() => makeCode(p)}>
                      <KeyRound size={14} /> New sign-in code
                    </button>
                    <button className="btn btn-ghost btn-sm" onClick={() => setRenaming({ id: p.id, name: p.name })}>
                      <Pencil size={14} /> Rename
                    </button>
                    {!mine && (
                      <button className="btn btn-ghost btn-sm" onClick={() => signOutAll(p)} title="For a lost phone or laptop">
                        <LogOut size={14} /> Sign out everywhere
                      </button>
                    )}
                    {!mine && !p.isAdmin && (
                      <button className="btn btn-ghost btn-sm btn-danger" onClick={() => askDelete(p)}>
                        <Trash2 size={14} /> Delete
                      </button>
                    )}
                  </div>

                  {shown?.personId === p.id && (
                    <div className="code-box" role="status">
                      <div>
                        <div className="code-text" aria-label="One-time sign-in code">
                          {shown.code}
                        </div>
                        <small>
                          {address ? `Server address: ${address}. ` : ''}Works once, for {CODE_LIFETIMES.find((c) => c.minutes === shown.minutes)?.label ?? `${shown.minutes} minutes`}. Give it to {p.name}; it is not shown again.
                        </small>
                      </div>
                      <button className="btn btn-sm" onClick={() => copy(shown.code)}>
                        <Copy size={14} /> Copy
                      </button>
                    </div>
                  )}
                </section>
              );
            })}
            {people.length === 1 && (
              <p className="people-note">
                <Plus size={13} style={{ verticalAlign: '-2px' }} /> You are the only person so far. Add someone above.
              </p>
            )}
          </>
        )}
      </div>

      <dialog ref={dialog} className="confirm" aria-labelledby="del-title" onClose={() => setRemoving(null)}>
        <form onSubmit={confirmDelete}>
          <h1 id="del-title">Delete {removing?.name}?</h1>
          <p>
            This removes {removing?.name}, their devices and every task, project and file they have on this server. It cannot be undone. Make a backup first if you are not sure.
          </p>
          <label>
            <span>
              Type <strong>{removing?.name}</strong> to confirm
            </span>
            <input value={typed} onChange={(e) => setTyped(e.target.value)} autoComplete="off" spellCheck={false} />
          </label>
          <div className="confirm-buttons">
            <button type="button" className="btn" ref={cancelButton} onClick={() => dialog.current?.close()}>
              Cancel
            </button>
            <button type="submit" className="btn btn-danger" disabled={!removing || !deleteConfirmed(typed, removing.name)}>
              Delete for good
            </button>
          </div>
        </form>
      </dialog>
    </div>
  );
}

function Stat({ label, value }: { label: string; value: string }) {
  return (
    <div className="stat">
      <div className="stat-n">{value}</div>
      <div className="stat-l">{label}</div>
    </div>
  );
}
