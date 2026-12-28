import { useState, type FormEvent } from 'react';
import { Check } from 'lucide-react';
import { api } from '../api';
import { PALETTE, possibleParents, projectColour } from '../lib/tasks';
import { useData } from '../state/data';
import { useToast } from '../state/toast';
import { Modal } from '../ui/Modal';
import type { Project } from '../types';

export function ColourPicker({ value, onPick }: { value: number; onPick: (c: number) => void }) {
  return (
    <div className="swatches" role="radiogroup" aria-label="Colour">
      {PALETTE.map((c, i) => (
        <button key={c} type="button" role="radio" aria-checked={c === value} aria-label={`Colour ${i + 1}`} style={{ background: projectColour({ color: c }) }} onClick={() => onPick(c)}>
          {c === value && <Check size={15} strokeWidth={3} />}
        </button>
      ))}
    </div>
  );
}

/** Makes a project, or changes one: its name, colour and the project it is nested in. */
export function ProjectDialog({ project, onClose, onMade }: { project?: Project; onClose: () => void; onMade?: (id: string) => void }) {
  const { projects, createProject, updateProject, canManage, refresh } = useData();
  const { toast, error } = useToast();
  const [name, setName] = useState(project?.name ?? '');
  const [color, setColor] = useState(typeof project?.color === 'number' ? project.color : PALETTE[6]);
  const [parent, setParent] = useState(project?.parent_id ?? '');
  const [joining, setJoining] = useState(false);
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  // A member of someone else's project keeps it where they like in their own list, but not its name or colour.
  const own = !project || canManage(project.id);
  const parents = possibleParents(projects, project?.id ?? null);

  async function save(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    if (joining) {
      try {
        const { projectId } = await api.join(code.trim());
        await refresh();
        toast('You joined the project');
        onMade?.(projectId);
        onClose();
      } catch (x) {
        error(x instanceof Error ? x.message : 'Could not join.');
      }
    } else if (project) {
      const patch = {
        ...(own && name.trim() !== project.name ? { name: name.trim() } : {}),
        ...(own && color !== project.color ? { color } : {}),
        ...((parent || null) !== project.parent_id ? { parent_id: parent || null } : {}),
      };
      if (!Object.keys(patch).length || (await updateProject(project.id, patch))) onClose();
    } else {
      const made = await createProject({ name: name.trim(), color, parent_id: parent || null });
      if (made) {
        onMade?.(made.id);
        onClose();
      }
    }
    setBusy(false);
  }

  return (
    <Modal title={joining ? 'Join a shared project' : project ? 'Edit project' : 'New project'} onClose={onClose}>
      <form onSubmit={(e) => void save(e)}>
        {joining ? (
          <label className="field">
            Invitation code
            <input autoFocus value={code} placeholder="ABCD-2345" maxLength={20} autoComplete="off" onChange={(e) => setCode(e.target.value.toUpperCase())} />
          </label>
        ) : (
          <>
            {own && (
              <>
                <label className="field">
                  Name
                  <input autoFocus value={name} maxLength={100} onChange={(e) => setName(e.target.value)} />
                </label>
                <ColourPicker value={color} onPick={setColor} />
              </>
            )}
            <label className="field">
              Nest inside
              <select value={parent} onChange={(e) => setParent(e.target.value)}>
                <option value="">Top level</option>
                {parents.map(({ project: p, depth }) => (
                  <option key={p.id} value={p.id}>
                    {'\u00a0'.repeat(depth * 4) + p.name}
                  </option>
                ))}
              </select>
            </label>
          </>
        )}
        <div className="dialog-foot">
          {!project && (
            <button type="button" className="text-btn" onClick={() => setJoining(!joining)}>
              {joining ? 'Make a new project instead' : 'Join a shared project'}
            </button>
          )}
          <span className="spacer" />
          <button type="button" className="btn btn-ghost" onClick={onClose}>
            Cancel
          </button>
          <button className="btn btn-primary" disabled={busy || (joining ? !code.trim() : !name.trim())}>
            {joining ? 'Join' : 'Save'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

export function DeleteProjectDialog({ project, onClose, onDeleted }: { project: Project; onClose: () => void; onDeleted: () => void }) {
  const { tasks, deleteProject, shareOf } = useData();
  const open = tasks.filter((t) => t.project_id === project.id).length;
  const remove = (tasksToo: boolean) => {
    onClose();
    onDeleted();
    void deleteProject(project, tasksToo);
  };
  return (
    <Modal title={`Delete “${project.name}”?`} onClose={onClose}>
      <p>
        {open ? `What should happen to its ${open} open task${open === 1 ? '' : 's'}?` : 'It holds no open tasks.'}
        {shareOf(project.id) ? ' The project goes away for everyone in it.' : ''}
      </p>
      <div className="dialog-foot">
        <span className="spacer" />
        <button className="btn btn-ghost" onClick={onClose}>
          Cancel
        </button>
        {open > 0 && (
          <button className="btn" onClick={() => remove(false)}>
            Move to Inbox
          </button>
        )}
        <button className="btn btn-danger" onClick={() => remove(true)}>
          {open ? 'Delete tasks too' : 'Delete'}
        </button>
      </div>
    </Modal>
  );
}
