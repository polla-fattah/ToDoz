import { useState } from 'react';
import { Copy, UserPlus } from 'lucide-react';
import { api } from '../api';
import { useData } from '../state/data';
import { useToast } from '../state/toast';
import { Modal } from '../ui/Modal';
import type { Member, Project, Role } from '../types';

const ROLE_NAMES: Record<Role, string> = { owner: 'Owner', admin: 'Admin', member: 'Member', viewer: 'Read only' };
const ROLE_HELP: Partial<Record<Role, string>> = {
  admin: 'Can also change the project, its sections and its people.',
  member: 'Adds, changes, completes and deletes tasks, and comments.',
  viewer: 'Looks only.',
};

interface Question {
  title: string;
  text: string;
  action: string;
  run: () => Promise<void>;
}

/** Who is in a project, what each may do, and how to invite or remove people: the same as in the apps. */
export function ShareDialog({ project, onClose, onLeft }: { project: Project; onClose: () => void; onLeft: () => void }) {
  const { shareOf, me, refresh } = useData();
  const { toast, error } = useToast();
  const [busy, setBusy] = useState(false);
  const [role, setRole] = useState<Role>('member');
  const [code, setCode] = useState('');
  const [ask, setAsk] = useState<Question | null>(null);
  const share = shareOf(project.id);
  const mine: Role = share?.myRole ?? 'owner';
  const manages = mine === 'owner' || mine === 'admin';
  const roles: Role[] = mine === 'owner' ? ['admin', 'member', 'viewer'] : ['member', 'viewer'];

  async function run(action: () => Promise<unknown>, done?: string) {
    setBusy(true);
    try {
      await action();
      await refresh();
      if (done) toast(done);
    } catch (e) {
      error(e instanceof Error ? e.message : 'That did not work.');
    } finally {
      setBusy(false);
      setAsk(null);
    }
  }

  const mayChange = (m: Member) => m.id !== me && m.role !== 'owner' && manages && (m.role !== 'admin' || mine === 'owner');
  const change = (m: Member, to: string) => {
    if (to !== 'remove') return void run(() => api.setRole(project.id, m.id, to as Role), `${m.name} is now ${ROLE_NAMES[to as Role].toLowerCase()}`);
    setAsk({
      title: `Remove ${m.name}?`,
      text: 'They lose this project on their devices. The tasks stay for everyone else, and tasks assigned to them become unassigned.',
      action: 'Remove',
      run: () => run(() => api.removeMember(project.id, m.id), `${m.name} was removed`),
    });
  };

  if (ask) {
    return (
      <Modal key="ask" title={ask.title} onClose={() => setAsk(null)}>
        <p>{ask.text}</p>
        <div className="dialog-foot">
          <span className="spacer" />
          <button className="btn btn-ghost" onClick={() => setAsk(null)}>
            Cancel
          </button>
          <button className="btn btn-danger" disabled={busy} onClick={() => void ask.run()}>
            {ask.action}
          </button>
        </div>
      </Modal>
    );
  }

  return (
    <Modal key="people" title={share ? `People in ${project.name}` : `Share ${project.name}`} onClose={onClose}>
      <p>
        {share && share.members.length > 1
          ? 'Everyone here sees this project’s tasks, sections and comments. Your Inbox, Today and other projects stay private.'
          : 'Invite someone and they see this project’s tasks, sections and comments. Everything else of yours stays private.'}
      </p>
      {share && (
        <ul className="members">
          {share.members.map((m) => (
            <li key={m.id}>
              <span className="avatar">{(m.name.trim()[0] ?? '?').toUpperCase()}</span>
              <span className="who">{m.id === me ? `${m.name} (you)` : m.name}</span>
              {mayChange(m) ? (
                <select value={m.role} disabled={busy} aria-label={`What ${m.name} may do`} onChange={(e) => change(m, e.target.value)}>
                  {(roles.includes(m.role) ? roles : [m.role, ...roles]).map((r) => (
                    <option key={r} value={r}>
                      {ROLE_NAMES[r]}
                    </option>
                  ))}
                  <option value="remove">Remove…</option>
                </select>
              ) : (
                <span className="role">{ROLE_NAMES[m.role]}</span>
              )}
            </li>
          ))}
        </ul>
      )}
      {manages &&
        (code ? (
          <div className="invite-code">
            <strong>{code}</strong>
            <button
              className="btn btn-sm"
              onClick={() =>
                void navigator.clipboard
                  .writeText(code)
                  .then(() => toast('Code copied'))
                  .catch(() => error('Could not copy. Select the code instead.'))
              }
            >
              <Copy size={14} /> Copy
            </button>
            <span>Give this code to one person. They open New project, then “Join a shared project”. It works once, for 24 hours, and they need an account on this server.</span>
          </div>
        ) : (
          <div className="invite">
            <select value={role} aria-label="What the new person may do" onChange={(e) => setRole(e.target.value as Role)}>
              {roles.map((r) => (
                <option key={r} value={r}>
                  {ROLE_NAMES[r]}
                </option>
              ))}
            </select>
            <button className="btn btn-primary" disabled={busy} onClick={() => void run(async () => setCode((await api.invite(project.id, role)).code))}>
              <UserPlus size={15} /> Invite someone
            </button>
            <span>{ROLE_HELP[role]}</span>
          </div>
        ))}
      <p className="editor-note">Sharing is not end-to-end encrypted: the person who runs the server can read shared tasks, like all your tasks.</p>
      <div className="dialog-foot">
        {share && (
          <button
            className="btn btn-ghost btn-danger"
            onClick={() =>
              setAsk(
                mine === 'owner'
                  ? { title: 'Stop sharing?', text: 'Everyone else loses this project on their devices. You keep it with all its tasks.', action: 'Stop sharing', run: () => run(() => api.stopSharing(project.id), 'This project is private again') }
                  : {
                      title: 'Leave this project?',
                      text: 'It disappears from your devices. Tasks assigned to you become unassigned.',
                      action: 'Leave',
                      run: () =>
                        run(async () => {
                          await api.removeMember(project.id, 'me');
                          onClose();
                          onLeft();
                        }, 'You left the project'),
                    },
              )
            }
          >
            {mine === 'owner' ? 'Stop sharing' : 'Leave project'}
          </button>
        )}
        <span className="spacer" />
        <button className="btn" onClick={onClose}>
          Done
        </button>
      </div>
    </Modal>
  );
}
