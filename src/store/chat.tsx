// Application chat: which conversations this user may open, their unread counts, and the one
// chat window (rendered here, so every entry point opens the same conversation in place without
// changing page, portal or any form state). The server decides access: an application missing
// from my_application_chats() has no chat for this user. Realtime events only mean "something
// changed"; the data is always re-read through RLS.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { supabase } from '../auth/auth';
import { useStore } from './store';
import ChatWindow from '../components/ApplicationChat';
import { FILE_COLUMNS, uploadApplicationFile, uploadThreadFile, type AppFile, type PendingFile } from '../lib/appFiles';

export interface ChatSummary {
  unread: number;
  total: number;
  lastMessageAt: string | null;
}
export interface ChatMessage {
  id: number;
  applicationId: string;
  senderId: string | null;
  senderName: string;
  senderRole: string;
  senderOrg: string;
  body: string;
  clientId: string;
  createdAt: string;
  /** Staff-only note (0071): never returned to agents. */
  internal: boolean;
  /** Document shared with this message (0071). */
  file: AppFile | null;
}
export interface ChatContextInfo {
  id: string;
  ref: string;
  status: string;
  intake: string;
  student: string;
  university: string | null;
  course: string | null;
  partner: string | null;
  myLastReadId: number;
  reads: { userId: string; name: string; lastReadId: number }[];
}

/** One row of the Messages page: application header and counts, never message text. */
export interface ChatInboxRow {
  applicationId: string;
  ref: string;
  student: string;
  university: string | null;
  course: string | null;
  partner: string | null;
  status: string;
  intake: string;
  unread: number;
  total: number;
  lastMessageAt: string | null;
  lastSender: string | null;
}

/** Everything the chat needs from the backend (a development harness can supply its own). */
export interface ChatApi {
  summaries(): Promise<Record<string, ChatSummary>>;
  /** Conversations this user may open; `all` includes applications without messages yet. */
  inbox(opts: { search?: string; all?: boolean; limit?: number }): Promise<ChatInboxRow[]>;
  context(applicationId: string): Promise<ChatContextInfo>;
  messages(applicationId: string, opts: { before?: number; limit: number }): Promise<ChatMessage[]>;
  send(applicationId: string, body: string, clientId: string, opts?: { internal?: boolean; fileId?: string | null }): Promise<ChatMessage>;
  markRead(applicationId: string, upto: number): Promise<void>;
  /** Uploads a document for the application; returns its id, to send with a message. */
  upload(applicationId: string, p: PendingFile, internal: boolean): Promise<string>;
  /** Calls back on any visible change or reconnection; returns an unsubscribe function. */
  subscribe(applicationId: string | null, onChange: () => void): () => void;
}

/** Imported (spreadsheet) application conversations have the id 'p:<imported application id>' (0076). */
export const importedId = (threadId: string) => (threadId.startsWith('p:') ? threadId.slice(2) : null);
export const threadIdOf = (r: { application_id?: string | null; preference_id?: string | null }) =>
  r.application_id ?? (r.preference_id ? `p:${r.preference_id}` : '');

const toMessage = (r: Record<string, unknown>): ChatMessage => ({
  id: Number(r.id), applicationId: threadIdOf(r as { application_id?: string | null; preference_id?: string | null }), senderId: (r.sender_id as string) ?? null, senderName: r.sender_name as string,
  senderRole: r.sender_role as string, senderOrg: r.sender_org as string, body: r.body as string, clientId: r.client_id as string, createdAt: r.created_at as string,
  internal: !!r.internal, file: (r.file as AppFile | null) ?? null,
});

const supabaseApi: ChatApi = {
  async summaries() {
    // 0076: CRM and imported applications (thread id = CRM application id, or 'p:<imported application id>').
    const { data, error } = await supabase!.rpc('my_chat_threads');
    if (error) throw error;
    const out: Record<string, ChatSummary> = {};
    for (const r of (data ?? []) as { thread_id: string; unread: number; total: number; last_message_at: string | null }[])
      out[r.thread_id] = { unread: Number(r.unread), total: Number(r.total), lastMessageAt: r.last_message_at };
    return out;
  },
  async inbox({ search, all, limit }) {
    const { data, error } = await supabase!.rpc('my_thread_inbox', { p_search: search?.trim() || null, p_all: !!all, p_limit: limit ?? 100 });
    if (error) throw error;
    return ((data ?? []) as Record<string, unknown>[]).map((r) => ({
      applicationId: r.application_id as string, ref: r.ref as string, student: r.student as string, university: (r.university as string) ?? null,
      course: (r.course as string) ?? null, partner: (r.partner as string) ?? null, status: r.status as string, intake: (r.intake as string) ?? '',
      unread: Number(r.unread), total: Number(r.total), lastMessageAt: (r.last_message_at as string) ?? null, lastSender: (r.last_sender as string) ?? null,
    }));
  },
  async context(applicationId) {
    const { data, error } = await supabase!.rpc('thread_context', { p_thread: applicationId });
    if (error) throw error;
    return data as ChatContextInfo;
  },
  async messages(applicationId, { before, limit }) {
    let q = supabase!.from('application_messages').select(`id, application_id, preference_id, sender_id, sender_name, sender_role, sender_org, body, client_id, created_at, internal, file_id, file:application_files(${FILE_COLUMNS})`);
    const pref = importedId(applicationId);
    q = pref ? q.eq('preference_id', pref) : q.eq('application_id', applicationId);
    if (before) q = q.lt('id', before);
    const { data, error } = await q.order('id', { ascending: false }).limit(limit);
    if (error) throw error;
    return (data ?? []).map(toMessage);
  },
  async send(applicationId, body, clientId, opts) {
    const { data, error } = await supabase!.rpc('send_thread_message', {
      p_thread: applicationId, p_body: body, p_client_id: clientId, p_internal: !!opts?.internal, p_file: opts?.fileId ?? null,
    });
    if (error) throw error;
    const row = data as Record<string, unknown>;
    // The attachment itself is read through its own access rule.
    if (row.file_id) {
      const { data: f } = await supabase!.from('application_files').select(FILE_COLUMNS).eq('id', row.file_id as string).maybeSingle();
      row.file = f ?? null;
    }
    return toMessage(row);
  },
  upload(applicationId, p, internal) {
    return importedId(applicationId) ? uploadThreadFile(applicationId, p, internal) : uploadApplicationFile(applicationId, p, { internal, source: 'message' });
  },
  async markRead(applicationId, upto) {
    const { error } = await supabase!.rpc('mark_thread_read', { p_thread: applicationId, p_upto: upto });
    if (error) throw error;
  },
  subscribe(applicationId, onChange) {
    if (!supabase) return () => undefined;
    const sb = supabase;
    const tag = `${applicationId ?? 'all'}-${Math.random().toString(36).slice(2, 8)}`;
    const pref = applicationId ? importedId(applicationId) : null;
    const filter = applicationId ? { filter: pref ? `preference_id=eq.${pref}` : `application_id=eq.${applicationId}` } : {};
    const channels = ['application_messages', 'application_chat_reads'].map((table) => {
      let seen = false;
      return sb
        .channel(`chat-${table}-${tag}`)
        .on('postgres_changes', { event: '*', schema: 'public', table, ...filter }, () => onChange())
        .subscribe((s) => {
          // Coming back after a dropped connection: re-read whatever was missed.
          if (s === 'SUBSCRIBED') {
            if (seen) onChange();
            seen = true;
          }
        });
    });
    return () => channels.forEach((c) => void sb.removeChannel(c));
  },
};

interface ChatValue {
  api: ChatApi;
  chats: Record<string, ChatSummary>;
  totalUnread: number;
  openId: string | null;
  openChat: (applicationId: string) => void;
  closeChat: () => void;
  refresh: () => void;
  /** Unsent text per application, kept while the window is closed. */
  drafts: React.MutableRefObject<Record<string, string>>;
}

const noop = () => undefined;
const ChatCtx = createContext<ChatValue>({
  api: supabaseApi, chats: {}, totalUnread: 0, openId: null, openChat: noop, closeChat: noop, refresh: noop, drafts: { current: {} },
});
export const useChat = () => useContext(ChatCtx);

export function ChatProvider({ children, api = supabaseApi }: { children: ReactNode; api?: ChatApi }) {
  const { session, db } = useStore();
  const userId = session?.userId;
  const [chats, setChats] = useState<Record<string, ChatSummary>>({});
  const [openId, setOpenId] = useState<string | null>(null);
  const drafts = useRef<Record<string, string>>({});

  const timer = useRef(0);
  const load = useCallback(() => {
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => {
      api.summaries().then(setChats).catch(() => undefined); // keeps the last known counts when offline
    }, 200);
  }, [api]);

  useEffect(() => {
    drafts.current = {};
    setOpenId(null);
    setChats({});
    if (!userId) return;
    load();
    const unsubscribe = api.subscribe(null, load);
    // Safety net: events are not the only source of truth.
    const reconcile = () => document.visibilityState === 'visible' && load();
    const poll = window.setInterval(reconcile, 60_000);
    document.addEventListener('visibilitychange', reconcile);
    window.addEventListener('online', reconcile);
    return () => {
      unsubscribe();
      window.clearInterval(poll);
      window.clearTimeout(timer.current);
      document.removeEventListener('visibilitychange', reconcile);
      window.removeEventListener('online', reconcile);
    };
  }, [userId, api, load]);

  // A new application or (re)assignment changes which conversations are available.
  const appKey = db.applications.map((a) => `${a.id}:${a.assignedTo ?? ''}`).join('|');
  useEffect(() => {
    if (userId) load();
  }, [appKey, userId, load]);

  const value = useMemo<ChatValue>(
    () => ({
      api, chats, drafts, openId, refresh: load,
      totalUnread: Object.values(chats).reduce((s, c) => s + c.unread, 0),
      openChat: setOpenId,
      closeChat: () => setOpenId(null),
    }),
    [api, chats, openId, load],
  );
  return (
    <ChatCtx.Provider value={value}>
      {children}
      {openId && <ChatWindow key={openId} applicationId={openId} />}
    </ChatCtx.Provider>
  );
}
