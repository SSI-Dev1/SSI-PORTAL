// Collapsible navigation for the Admin and Client portals.
//
//  ≥1024px  fixed sidebar: expanded (264px) or icon rail (76px); choice remembered per browser.
//           Only the toggle (or Ctrl/⌘+B) changes it — the sidebar never expands on hover.
//  768–1023 compact icon rail; the expand button opens the full menu as a drawer.
//  <768     hidden; the top-bar menu button opens a slide-out drawer.
import { Fragment, useCallback, useEffect, useMemo, useState } from 'react';
import { NavLink, useNavigate } from 'react-router-dom';
import { partnershipFocused } from '../lib/agencies';
import { partnerSuccessFocused } from '../lib/clients';
import { FocusScope } from '@radix-ui/react-focus-scope';
import { GraduationCap, Linkedin, Plus, Send, Handshake, AlertTriangle, BadgePercent, Briefcase, Crown, FolderLock, Laptop, ListChecks, CalendarClock, CalendarRange, Scale,
  BarChart3,
  BookOpen,
  Building2,
  UserPlus,
  ArrowLeftRight,
  Bell,
  CalendarDays,
  ChevronDown,
  ChevronLeft,
  ClipboardCheck,
  ClipboardList,
  Clock,
  Coffee,
  FilePen,
  History,
  LogOut,
  Palmtree,
  Timer,
  UserCog,
  FileStack,
  FileCheck2,
  FileText,
  Landmark,
  LayoutDashboard,
  ListFilter,
  ListTodo,
  MessagesSquare,
  Megaphone,
  Settings,
  Sparkles,
  UserCircle2,
  Users,
  UsersRound,
  Wallet,
  X,
  type LucideIcon,
  GripVertical,
  ChevronUp,
} from 'lucide-react';
import { Logo, LogoMark } from '../components/brand';
import { Menu, Tooltip } from '../components/ui';
import { cn } from '../lib/utils';
import type { Session } from '../data/types';
import { canOpen, canOpenPath, canSwitchPortals, hrPrimary, isHR } from '../auth/roles';
import { lockScroll } from '../lib/scrollLock';

export const SIDEBAR_EXPANDED = 264;
export const SIDEBAR_RAIL = 76;

interface NavItem {
  to: string;
  label: string;
  icon: LucideIcon;
}
interface NavSection {
  id: string;
  title: string;
  items: NavItem[];
}

const adminNav: NavSection[] = [
  { id: 'overview', title: 'Overview', items: [
    { to: 'dashboard', label: 'Dashboard', icon: LayoutDashboard },
    { to: 'reports', label: 'Reports', icon: BarChart3 },
  ] },
  { id: 'people', title: 'Partners & Students', items: [
    { to: 'agencies', label: 'Agencies', icon: Handshake },
    { to: 'agencies/linkedin', label: 'LinkedIn Outreach', icon: Linkedin },
    { to: 'partners', label: 'Clients & Branches', icon: Building2 },
    { to: 'partners/manage', label: 'Partner Management', icon: UserPlus },
    { to: 'university-partnerships', label: 'University Partnerships', icon: GraduationCap },
    { to: 'leads', label: 'Leads', icon: UserPlus },
    { to: 'students', label: 'Students', icon: Users },
    { to: 'applications', label: 'Applications', icon: FileStack },
    { to: 'messages', label: 'Messages', icon: MessagesSquare },
    { to: 'assessments', label: 'Profile Assessment', icon: ClipboardCheck },
  ] },
  { id: 'catalogue', title: 'Catalogue', items: [
    { to: 'providers', label: 'Education Providers', icon: Landmark },
    { to: 'course-search', label: 'Advanced Course Search', icon: ListFilter },
    { to: 'courses', label: 'Courses', icon: BookOpen },
  ] },
  { id: 'operations', title: 'Operations', items: [
    { to: 'documents', label: 'Documents', icon: FileText },
    { to: 'finance', label: 'Finance', icon: Wallet },
    { to: 'commissions', label: 'Commission Management', icon: BadgePercent },
    { to: 'tasks', label: 'Tasks & Reminders', icon: ListTodo },
  ] },
  { id: 'comms', title: 'Communication', items: [{ to: 'updates', label: 'Important Updates', icon: Megaphone }] },
  { id: 'workforce', title: 'People', items: [{ to: 'work-reports', label: 'Daily Work Reports', icon: ClipboardList }] },
  { id: 'system', title: 'System', items: [
    { to: 'users', label: 'User Management', icon: UsersRound },
    { to: 'leave-settings', label: 'Leave Configuration', icon: Palmtree },
    { to: 'settings', label: 'Settings', icon: Settings },
  ] },
];

// Staff Portal: employees other than Super Admin / Admin Staff. Items still filter by permission.
const staffNav: NavSection[] = [
  { id: 'overview', title: 'Overview', items: [
    { to: 'dashboard', label: 'Staff Dashboard', icon: LayoutDashboard },
    { to: 'reports', label: 'Reports', icon: BarChart3 },
  ] },
  { id: 'work', title: 'My Work', items: [
    { to: 'agencies', label: 'Agencies', icon: Handshake },
    { to: 'agencies/linkedin', label: 'LinkedIn Outreach', icon: Linkedin },
    { to: 'partners/manage', label: 'Partner Management', icon: UserPlus },
    { to: 'university-partnerships', label: 'University Partnerships', icon: GraduationCap },
    { to: 'leads', label: 'Leads', icon: UserPlus },
    { to: 'students', label: 'Students', icon: Users },
    { to: 'applications', label: 'Applications', icon: FileStack },
    { to: 'messages', label: 'Messages', icon: MessagesSquare },
    { to: 'assessments', label: 'Profile Assessment', icon: ClipboardCheck },
    { to: 'documents', label: 'Document Verification', icon: FileCheck2 },
    { to: 'tasks', label: 'Tasks & Reminders', icon: ListTodo },
    { to: 'course-finder', label: 'Course Finder', icon: Sparkles },
    { to: 'course-search', label: 'Advanced Course Search', icon: ListFilter },
  ] },
  { id: 'operations', title: 'Operations', items: [
    { to: 'finance', label: 'Finance', icon: Wallet },
    { to: 'commissions', label: 'Commission Management', icon: BadgePercent },
    { to: 'providers', label: 'Education Providers', icon: Landmark },
    { to: 'courses', label: 'Courses', icon: BookOpen },
    { to: 'updates', label: 'Important Updates', icon: Megaphone },
    { to: 'work-reports', label: 'Daily Work Reports', icon: ClipboardList },
  ] },
  { id: 'account', title: 'Account', items: [{ to: 'profile', label: 'My Profile', icon: UserCircle2 }] },
];

// Employee workspace (self-service): the same for every designation except the report
// template, the team section (managers) and the work tools their permissions allow.
const employeeNav: NavSection[] = [
  { id: 'w-overview', title: 'My Workspace', items: [
    { to: 'work/dashboard', label: 'Dashboard', icon: LayoutDashboard },
    { to: 'work/report', label: 'My Daily Work Report', icon: ClipboardList },
    { to: 'work/reports', label: 'Report History', icon: History },
    { to: 'work/assigned', label: 'My Assigned Tasks', icon: ListChecks },
  ] },
  { id: 'w-self', title: 'Self Service', items: [
    { to: 'work/profile', label: 'My Profile', icon: UserCircle2 },
    { to: 'work/attendance', label: 'My Attendance', icon: Clock },
    { to: 'work/leave', label: 'My Leave', icon: Palmtree },
    { to: 'work/documents', label: 'My Documents', icon: FolderLock },
    { to: 'work/team-members', label: 'My Team Members', icon: Users },
    { to: 'work/holidays', label: 'Holidays', icon: CalendarDays },
  ] },
  { id: 'w-team', title: 'Team', items: [
    { to: 'work/team', label: 'Team & Approvals', icon: UsersRound },
    { to: 'work/assignments', label: 'Team Assignments', icon: Briefcase },
  ] },
  { id: 'w-tools', title: 'Work Tools', items: [
    { to: 'agencies', label: 'Agencies', icon: Handshake },
    { to: 'agencies/linkedin', label: 'LinkedIn Outreach', icon: Linkedin },
    { to: 'university-partnerships', label: 'University Partnerships', icon: GraduationCap },
    { to: 'applications', label: 'Applications', icon: FileStack },
    { to: 'messages', label: 'Messages', icon: MessagesSquare },
    { to: 'leads', label: 'Leads', icon: UserPlus },
    { to: 'students', label: 'Students', icon: Users },
    { to: 'course-finder', label: 'Course Finder', icon: Sparkles },
    { to: 'course-search', label: 'Advanced Course Search', icon: ListFilter },
    { to: 'tasks', label: 'Tasks & Reminders', icon: ListTodo },
    { to: 'commissions', label: 'Commissions', icon: BadgePercent },
  ] },
];

const hrNav: NavSection[] = [
  { id: 'hr-overview', title: 'HR Management', items: [{ to: 'hr/dashboard', label: 'Dashboard', icon: LayoutDashboard }] },
  { id: 'hr-people', title: 'People', items: [
    { to: 'hr/employees', label: 'Employees', icon: UserCog },
    { to: 'hr/departments', label: 'Departments', icon: Building2 },
    { to: 'hr/designations', label: 'Designations', icon: Briefcase },
  ] },
  { id: 'hr-leadership', title: 'Leadership', items: [{ to: 'hr/management', label: 'Management', icon: Crown }] },
  { id: 'hr-work', title: 'Work', items: [
    { to: 'hr/work', label: 'Work Assignment', icon: Briefcase },
    { to: 'hr/my-tasks', label: 'My Assigned Tasks', icon: ListChecks },
    { to: 'hr/work-reports', label: 'Daily Work Reports', icon: ClipboardList },
  ] },
  { id: 'hr-time', title: 'Attendance', items: [
    { to: 'hr/attendance', label: 'Attendance', icon: Clock },
    { to: 'hr/exceptions', label: 'Attendance Exceptions', icon: AlertTriangle },
    { to: 'hr/corrections', label: 'Attendance Corrections', icon: FilePen },
    { to: 'hr/early-checkout', label: 'Early Checkout', icon: LogOut },
    { to: 'hr/hours', label: 'Working Hours', icon: Timer },
  ] },
  { id: 'hr-leave', title: 'Leave', items: [
    { to: 'hr/leave', label: 'Leave Requests', icon: Palmtree },
    { to: 'hr/leave-balance', label: 'Leave Balance', icon: Scale },
    { to: 'hr/leave-calendar', label: 'Leave Calendar', icon: CalendarRange },
  ] },
  { id: 'hr-schedule', title: 'Schedule', items: [
    { to: 'hr/workforce-calendar', label: 'Workforce Calendar', icon: CalendarClock },
    { to: 'hr/holidays', label: 'Holiday Calendar', icon: CalendarDays },
  ] },
  { id: 'hr-company', title: 'Company', items: [{ to: 'hr/assets', label: 'Company Assets', icon: Laptop }] },
  { id: 'hr-docs', title: 'Documents', items: [{ to: 'hr/documents', label: 'Employee Documents', icon: FolderLock }] },
  { id: 'hr-reports', title: 'Reports', items: [{ to: 'hr/reports', label: 'HR Reports', icon: BarChart3 }] },
  { id: 'hr-comms', title: 'Communication', items: [{ to: 'hr/reminders', label: 'Employee Reminders', icon: Bell }] },
  { id: 'hr-settings', title: 'Settings', items: [{ to: 'hr/settings', label: 'HR Settings', icon: Settings }] },
];

export type WorkspaceId = 'business' | 'hr' | 'work';
/** Pages listed under "Work Tools" in the Employee Workspace (shared with the Staff Portal). */
const WORK_TOOLS = ['agencies', 'applications', 'messages', 'students', 'course-finder', 'course-search', 'tasks', 'commissions'];
const WS_NOW = 'ssi-workspace-now';

/**
 * Which menu to show. /…/hr and /…/work pages decide it; the shared Work Tools pages
 * (Applications, Students, Course Finder, Tasks) keep the workspace they were opened from, so
 * opening Applications from the Employee Workspace no longer switches to the Staff Portal menu.
 */
export const workspaceOf = (pathname: string): WorkspaceId => {
  const seg = pathname.split('/')[2] ?? '';
  let ws: WorkspaceId;
  if (seg === 'hr' || seg === 'work') ws = seg;
  else {
    let prev: string | null = null;
    try {
      prev = sessionStorage.getItem(WS_NOW);
    } catch {
      /* storage unavailable */
    }
    ws = prev === 'work' && WORK_TOOLS.includes(seg) ? 'work' : 'business';
  }
  try {
    sessionStorage.setItem(WS_NOW, ws);
  } catch {
    /* storage unavailable */
  }
  return ws;
};

/** Workspaces this user can switch between without signing in again. */
export function workspacesFor(session: Session | null, designationName: (id: string) => string) {
  // Only Super Admins switch portals; every other employee stays in one workspace.
  if (!session || !canSwitchPortals(session)) return [];
  const out: { id: string; label: string; to: string; designation?: string }[] = [
    { id: 'business', label: session.role === 'admin' ? 'Admin Portal' : 'Staff Portal', to: 'dashboard' },
  ];
  if (canOpen(session, 'hr')) out.push({ id: 'hr', label: 'HR Portal', to: isHR(session) ? 'hr/dashboard' : 'hr/employees' });
  for (const d of session.designations ?? []) out.push({ id: `work:${d}`, label: designationName(d), to: 'work/dashboard', designation: d });
  return out;
}

const WS_KEY = 'ssi-workspace';
/** The designation workspace last chosen (UI preference only; the server decides access). */
export function chosenDesignation(session: Session | null) {
  try {
    const v = localStorage.getItem(WS_KEY);
    if (v && session?.designations?.includes(v)) return v;
  } catch {
    /* storage unavailable */
  }
  return session?.designations?.[0];
}
export function chooseDesignation(id: string) {
  try {
    localStorage.setItem(WS_KEY, id);
  } catch {
    /* storage unavailable */
  }
  window.dispatchEvent(new Event('ssi-workspace'));
}

const clientNav: NavSection[] = [
  { id: 'overview', title: 'Overview', items: [{ to: 'dashboard', label: 'Dashboard', icon: LayoutDashboard }] },
  { id: 'students', title: 'Students', items: [
    { to: 'students', label: 'My Students', icon: Users },
    { to: 'applications', label: 'Applications', icon: FileStack },
    { to: 'messages', label: 'Messages', icon: MessagesSquare },
    { to: 'assessments', label: 'Profile Assessment', icon: ClipboardCheck },
    { to: 'course-finder', label: 'Course Finder', icon: Sparkles },
    { to: 'course-search', label: 'Advanced Course Search', icon: ListFilter },
  ] },
  { id: 'workspace', title: 'Workspace', items: [
    { to: 'documents', label: 'Documents', icon: FileText },
    { to: 'commission', label: 'Commission', icon: BadgePercent },
    { to: 'finance', label: 'Finance', icon: Wallet },
  ] },
  { id: 'comms', title: 'Communication', items: [{ to: 'updates', label: 'Important Updates', icon: Megaphone }] },
  // Partner Admin (and team managers they appoint) only; canOpen checks team.manage.
  { id: 'team', title: 'Organisation', items: [{ to: 'team-management', label: 'Team Management', icon: UsersRound }] },
  { id: 'account', title: 'Account', items: [{ to: 'profile', label: 'My Profile', icon: UserCircle2 }] },
];

// Partnership Officers (agencies permission, no student / application work): one menu for
// partnership work and their own employee self-service.
const partnershipNav: NavSection[] = [
  { id: 'p-overview', title: 'Overview', items: [{ to: 'dashboard', label: 'Dashboard', icon: LayoutDashboard }] },
  { id: 'p-manage', title: 'Partnership Management', items: [
    { to: 'agencies/new', label: 'Add Agency', icon: Plus },
    { to: 'agencies', label: 'Agency List', icon: Handshake },
    { to: 'agencies/linkedin', label: 'LinkedIn Outreach', icon: Linkedin },
    { to: 'partners', label: 'Clients & Branches', icon: Building2 },
    { to: 'partners/manage', label: 'Partner Management', icon: UserPlus },
    { to: 'university-partnerships', label: 'University Partnerships', icon: GraduationCap },
    { to: 'providers', label: 'Education Providers', icon: Landmark },
    { to: 'agencies/proposals', label: 'Proposals', icon: Send },
    { to: 'agencies/registrations', label: 'Partner Registrations', icon: ClipboardCheck },
    // Read-only Students (0072); shown only with the permission.
    { to: 'students', label: 'Students', icon: Users },
  ] },
  { id: 'p-work', title: 'My Workspace', items: [
    { to: 'work/report', label: 'My Daily Work Report', icon: ClipboardList },
    { to: 'work/reports', label: 'Report History', icon: History },
    { to: 'work/assigned', label: 'My Assigned Tasks', icon: ListChecks },
    { to: 'course-search', label: 'Advanced Course Search', icon: ListFilter },
  ] },
  { id: 'p-self', title: 'Employee Self-Service', items: [
    { to: 'work/profile', label: 'My Profile', icon: UserCircle2 },
    { to: 'work/attendance', label: 'My Attendance', icon: Clock },
    { to: 'work/leave', label: 'My Leave', icon: Palmtree },
    { to: 'work/documents', label: 'My Documents', icon: FolderLock },
    { to: 'work/team-members', label: 'My Team Members', icon: Users },
  ] },
];

/** Menu for this session: only modules its role / organisation may use (the database enforces the same). */
/**
 * One menu for an employee who cannot switch portals: their main work first, then their
 * employee self-service and (with HR access) the HR pages, so nothing needs a portal switch.
 */
// Partner Success Officers: their clients and their own work — no partnership development,
// registrations, proposals, imports or partner administration.
// Partner Success workspace (approved order): Dashboard, Work Tool, My Work and Operations,
// My Workspace, Self Service.
const partnerSuccessNav: NavSection[] = [
  { id: 'ps-overview', title: 'Dashboard', items: [{ to: 'dashboard', label: 'Overview', icon: LayoutDashboard }] },
  { id: 'ps-tools', title: 'Work Tool', items: [
    { to: 'leads', label: 'Leads', icon: UserPlus },
    { to: 'students', label: 'Student List', icon: Users },
    { to: 'assessments', label: 'Profile Assessment', icon: ClipboardCheck },
    { to: 'applications', label: 'Applications', icon: FileStack },
    { to: 'course-search', label: 'Advanced Course Search', icon: ListFilter },
    { to: 'messages', label: 'Messages', icon: MessagesSquare },
  ] },
  { id: 'ps-work', title: 'My Work and Operations', items: [
    { to: 'clients', label: 'Onboarded Client List', icon: Building2 },
    { to: 'clients/mine', label: 'My Clients', icon: Briefcase },
    { to: 'clients/activity', label: 'Partner Activity Log', icon: ListChecks },
    { to: 'work/assigned', label: 'My Assigned Tasks', icon: ListTodo },
  ] },
  { id: 'ps-workspace', title: 'My Workspace', items: [
    { to: 'work/report', label: 'My Daily Work Report', icon: ClipboardList },
    { to: 'work/reports', label: 'Report History', icon: History },
  ] },
  { id: 'ps-self', title: 'Self Service', items: [
    { to: 'work/profile', label: 'My Profile', icon: UserCircle2 },
    { to: 'work/attendance', label: 'My Attendance', icon: Clock },
    { to: 'work/leave', label: 'My Leave', icon: Palmtree },
    { to: 'work/documents', label: 'My Documents', icon: FolderLock },
    { to: 'work/team-members', label: 'My Team Members', icon: Users },
  ] },
];

function singleWorkspaceNav(session: Session): NavSection[] {
  const emp = !!(session as { employee?: boolean }).employee;
  const hr = canOpen(session, 'hr') ? hrNav : [];
  let parts: NavSection[];
  if (partnershipFocused(session) && emp) parts = [...partnershipNav, ...hr];
  else if (partnerSuccessFocused(session) && emp) parts = [...partnerSuccessNav, ...hr];
  else if (hrPrimary(session)) parts = [...hrNav, ...(emp ? employeeNav : [])];
  else if (session.role === 'staff' && emp) parts = [...employeeNav, ...staffNav, ...hr];
  else parts = [...(session.role === 'admin' ? adminNav : staffNav), ...(emp ? employeeNav : []), ...hr];
  const relabel: Record<string, string> = { 'work/dashboard': 'My Workspace', 'hr/dashboard': 'HR Dashboard' };
  const seenTo = new Set<string>();
  const seenLabel = new Set<string>();
  return parts.map((sec) => ({
    ...sec,
    items: sec.items
      // Employees use My Profile in self-service; the portal Profile / Settings page would be a duplicate.
      .filter((n) => !(emp && (n.to === 'profile' || n.to === 'settings')))
      .filter((n) => n.to !== 'students' || canOpen(session, 'students'))
      .map((n) => (relabel[n.to] ? { ...n, label: relabel[n.to] } : n))
      .filter((n) => {
        if (seenTo.has(n.to) || seenLabel.has(n.label)) return false;
        seenTo.add(n.to);
        seenLabel.add(n.label);
        return true;
      }),
  }));
}

/** Which navigation set a user sees — saved sidebar orders are kept per set. */
export function navSetKey(session: Session | null, workspace: WorkspaceId = 'business'): string {
  if (!session) return 'none';
  return session.role === 'client' ? 'client'
    : !canSwitchPortals(session) ? 'single'
    : workspace === 'hr' ? 'hr'
    : partnershipFocused(session) && (session as { employee?: boolean }).employee ? 'partnership'
    : partnerSuccessFocused(session) && (session as { employee?: boolean }).employee ? 'partner_success'
    : workspace === 'work' ? 'work'
    : session.role === 'admin' ? 'admin' : 'staff';
}

export function navFor(session: Session | null, workspace: WorkspaceId = 'business'): NavSection[] {
  if (!session) return [];
  const sets = session.role === 'client' ? clientNav
    : !canSwitchPortals(session) ? singleWorkspaceNav(session)
    : workspace === 'hr' ? hrNav
    : partnershipFocused(session) && (session as { employee?: boolean }).employee ? partnershipNav
    : partnerSuccessFocused(session) && (session as { employee?: boolean }).employee ? partnerSuccessNav
    : workspace === 'work' ? employeeNav
    : session.role === 'admin' ? adminNav : staffNav;
  const allowed = (to: string) => {
    return canOpenPath(session, to);
  };
  return sets.map((s) => ({ ...s, items: s.items.filter((n) => allowed(n.to)) })).filter((s) => s.items.length);
}

// ------------------------------------------------------------------ preferences

const PREF_KEY = 'ssi-sidebar';
interface Prefs {
  collapsed: boolean;
}
function readPrefs(): Prefs {
  try {
    // Older builds also stored `hoverExpand`; it is ignored now.
    const p = JSON.parse(localStorage.getItem(PREF_KEY) ?? '{}');
    return { collapsed: p.collapsed === true };
  } catch {
    return { collapsed: false };
  }
}

export function useMediaQuery(q: string) {
  const [match, setMatch] = useState(() => window.matchMedia(q).matches);
  useEffect(() => {
    const m = window.matchMedia(q);
    const h = () => setMatch(m.matches);
    h();
    m.addEventListener('change', h);
    return () => m.removeEventListener('change', h);
  }, [q]);
  return match;
}

export function useSidebarPrefs() {
  const [prefs, setPrefs] = useState<Prefs>(readPrefs);
  const update = useCallback((patch: Partial<Prefs>) => {
    setPrefs((p) => {
      const next = { ...p, ...patch };
      try {
        localStorage.setItem(PREF_KEY, JSON.stringify(next));
      } catch {
        /* private mode: still works for this visit */
      }
      return next;
    });
  }, []);
  return { ...prefs, update };
}

// ------------------------------------------------------------------ content

interface ContentProps {
  sections: NavSection[];
  base: string;
  collapsed: boolean;
  portal: 'admin' | 'staff' | 'client';
  orgName?: string;
  /** Overrides the portal name on the card (employees who do not switch portals). */
  portalLabel?: string;
  badges: Record<string, number>;
  /** Workspaces the user can switch between (internal users). */
  workspaces?: { id: string; label: string; to: string; designation?: string }[];
  currentWorkspace?: string;
  onClose?: () => void;
  closedSections: string[];
  onToggleSection: (id: string) => void;
  /** Sidebar customization: reorder the sections the user can see (presentation only). */
  customize?: { onSave: (ids: string[] | null) => Promise<boolean>; onSaveItems?: (section: string, keys: string[] | null) => Promise<boolean> };
}

function SidebarContent({
  sections,
  base,
  collapsed,
  portal,
  orgName,
  portalLabel,
  badges,
  workspaces = [],
  currentWorkspace,
  onClose,
  closedSections,
  onToggleSection,
  customize,
}: ContentProps) {
  const navigate = useNavigate();
  const [customizing, setCustomizing] = useState(false);
  const current = workspaces.find((w) => w.id === currentWorkspace);
  const fade = cn('whitespace-nowrap transition-[opacity,transform] duration-200', collapsed ? 'pointer-events-none -translate-x-1 opacity-0' : 'opacity-100');
  return (
    <div className="flex h-full flex-col overflow-hidden">
      {/* Brand + toggle */}
      <div className={cn('flex h-[76px] shrink-0 items-center', collapsed ? 'justify-center px-3' : 'justify-between gap-2 pl-6 pr-4')}>
        {collapsed ? <LogoMark size={36} /> : <Logo />}
        {onClose && (
          <button
            type="button"
            onClick={onClose}
            aria-label="Close menu"
            className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl text-ink-mute transition hover:bg-canvas hover:text-heading focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300"
          >
            <X className="h-5 w-5" />
          </button>
        )}
      </div>

      {/* Portal card */}
      <div className={cn('mx-4 shrink-0 overflow-hidden rounded-xl bg-gradient-to-br from-navy to-navy-600 text-white transition-all duration-300', collapsed ? 'mb-0 max-h-0 px-3.5 py-0 opacity-0' : 'mb-4 max-h-24 px-3.5 py-3 opacity-100')} aria-hidden={collapsed}>
        <div className="flex items-center justify-between gap-2">
          <div className="min-w-0">
            <div className="whitespace-nowrap text-[10.5px] font-semibold uppercase tracking-[0.14em] text-brand-300">
              {portalLabel ?? (current && current.id !== 'business' ? (current.id === 'hr' ? 'HR Portal' : 'Employee Workspace') : portal === 'admin' ? 'Admin Portal' : portal === 'staff' ? 'Staff Portal' : 'Partner Portal')}
            </div>
            <div className="mt-0.5 truncate text-[13px] font-semibold">
              {current?.designation ? current.label : portal === 'client' ? orgName : orgName || 'SSI GLOBAL · Head Office'}
            </div>
          </div>
          {workspaces.length > 1 && (
            <Menu
              width="w-60"
              trigger={() => (
                <button type="button" aria-label="Switch workspace" className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg bg-white/10 text-white transition hover:bg-white/20 focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300">
                  <ArrowLeftRight className="h-4 w-4" />
                </button>
              )}
              items={workspaces.map((w) => ({
                label: (w.id === currentWorkspace ? '✓ ' : '') + w.label,
                icon: w.id === 'hr' ? UserCog : w.designation ? Coffee : LayoutDashboard,
                onClick: () => {
                  if (w.designation) chooseDesignation(w.designation);
                  navigate(`${base}/${w.to}`);
                  onClose?.();
                },
              }))}
            />
          )}
        </div>
      </div>

      {customizing && customize ? (
        <SidebarCustomizer sections={sections} onSave={customize.onSave} onSaveItems={customize.onSaveItems} onDone={() => setCustomizing(false)} />
      ) : (
      <>
      {/* Navigation */}
      <nav className="sidebar-scroll flex-1 overflow-y-auto overflow-x-hidden px-3 pb-4" aria-label="Main">
        {sections.map((section, si) => {
          const closed = !collapsed && closedSections.includes(section.id);
          const listId = `nav-sec-${section.id}`;
          return (
            <div key={section.id} className={si ? 'mt-3' : ''}>
              {collapsed ? (
                si > 0 && <div className="mx-auto mb-3 h-px w-8 bg-line" aria-hidden />
              ) : (
                <button
                  type="button"
                  onClick={() => onToggleSection(section.id)}
                  aria-expanded={!closed}
                  aria-controls={listId}
                  className="group mb-1 flex w-full items-center justify-between rounded-lg px-[17px] py-1 text-[10.5px] font-semibold uppercase tracking-[0.13em] text-ink-mute transition hover:text-heading focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300"
                >
                  <span className="whitespace-nowrap">{section.title}</span>
                  <ChevronDown className={cn('h-3.5 w-3.5 opacity-0 transition group-hover:opacity-100 group-focus-visible:opacity-100', closed && '-rotate-90 opacity-100')} />
                </button>
              )}
              <div id={listId} className={cn('grid transition-[grid-template-rows] duration-200', closed ? 'grid-rows-[0fr]' : 'grid-rows-[1fr]')}>
                <ul className="min-h-0 space-y-0.5 overflow-hidden" aria-label={collapsed ? section.title : undefined}>
                  {section.items.map((item) => {
                    const badge = badges[item.to] ?? 0;
                    return (
                      <li key={item.to}>
                        <Tooltip content={collapsed ? (badge ? `${item.label} (${badge})` : item.label) : undefined} side="right">
                          <NavLink
                            to={`${base}/${item.to}`}
                            end={item.to === 'agencies' || item.to === 'clients'}
                            tabIndex={closed ? -1 : undefined}
                            aria-label={collapsed ? item.label : undefined}
                            className={({ isActive }) =>
                              cn(
                                'group relative flex h-10 items-center gap-3 rounded-xl px-[17px] text-[14px] font-medium transition-colors duration-200 focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300',
                                isActive ? 'bg-gradient-to-r from-brand-50 to-brand-50/30 text-rust' : 'text-ink-soft hover:bg-canvas hover:text-heading',
                              )
                            }
                          >
                            {({ isActive }) => (
                              <>
                                {isActive && <span className="absolute left-0 top-1/2 h-5 w-1 -translate-y-1/2 rounded-r-full bg-rust" />}
                                <item.icon className={cn('h-[18px] w-[18px] shrink-0 transition', isActive ? 'text-rust' : 'text-ink-mute group-hover:text-heading')} strokeWidth={1.9} />
                                <span className={cn('flex-1 truncate', fade)}>{item.label}</span>
                                {badge > 0 &&
                                  (collapsed ? (
                                    <span className="absolute right-2.5 top-2 h-2 w-2 rounded-full bg-rust ring-2 ring-surface" aria-hidden />
                                  ) : (
                                    <span className="rounded-full bg-rust px-1.5 py-px text-[10.5px] font-bold text-white">{badge}</span>
                                  ))}
                              </>
                            )}
                          </NavLink>
                        </Tooltip>
                      </li>
                    );
                  })}
                </ul>
              </div>
            </div>
          );
        })}
      </nav>
      {customize && !collapsed && sections.length > 2 && (
        <div className="shrink-0 border-t border-line px-3 py-2">
          <button type="button" onClick={() => setCustomizing(true)}
            className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs font-semibold text-ink-mute transition hover:bg-canvas hover:text-heading focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300">
            <GripVertical className="h-4 w-4" />Customize sidebar
          </button>
        </div>
      )}
      </>
      )}
    </div>
  );
}

/**
 * Customize Sidebar: reorder the visible sections (the first, Dashboard, stays first). Drag by the
 * handle on desktop, or use Move up / Move down (touch and keyboard). Only sections the user can
 * already see are listed — nothing new can be revealed. Save keeps it for this account on every
 * device; Cancel restores the saved order; Reset to Default restores the standard order.
 */
function SidebarCustomizer({ sections, onSave, onSaveItems, onDone }: {
  sections: NavSection[]; onSave: (ids: string[] | null) => Promise<boolean>;
  onSaveItems?: (section: string, keys: string[] | null) => Promise<boolean>; onDone: () => void;
}) {
  const [first, ...rest] = sections;
  const [order, setOrder] = useState(rest.map((x) => x.id));
  // Menu items inside each section (final specification): same moves, saved per section.
  const initialItems = useMemo(() => Object.fromEntries(sections.map((x) => [x.id, x.items.map((i) => i.to)])), [sections]);
  const [items, setItems] = useState<Record<string, string[]>>(initialItems);
  const [expanded, setExpanded] = useState<string | null>(null);
  const [dragItem, setDragItem] = useState<string | null>(null);
  const moveItem = (sec: string, from: number, to: number) => setItems((all) => {
    const list = all[sec] ?? [];
    if (to < 0 || to >= list.length || from === to) return all;
    const n = [...list];
    const [x] = n.splice(from, 1);
    n.splice(to, 0, x);
    return { ...all, [sec]: n };
  });
  const [dragging, setDragging] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const byId = new Map(sections.map((x) => [x.id, x]));
  const move = (from: number, to: number) => setOrder((o) => {
    if (to < 0 || to >= o.length || from === to) return o;
    const n = [...o];
    const [x] = n.splice(from, 1);
    n.splice(to, 0, x);
    return n;
  });
  const finish = async (ids: string[] | null) => {
    setBusy(true); setError('');
    let ok = await onSave(ids);
    if (ok && onSaveItems) {
      for (const sec of sections) {
        const now = ids === null ? null : items[sec.id];
        const changed = ids === null || (now ?? []).join('|') !== (initialItems[sec.id] ?? []).join('|');
        if (changed && sec.items.length > 1) ok = (await onSaveItems(sec.id, now)) && ok;
      }
    }
    setBusy(false);
    if (ok) onDone(); else setError('Not saved — check your connection and try again.');
  };
  return (
    <div className="flex min-h-0 flex-1 flex-col">
      <div className="px-5 pb-2">
        <div className="text-sm font-semibold text-heading">Customize sidebar</div>
        <p className="text-xs text-ink-mute">Drag a section by its handle, or use the arrows. Saved to your account on every device.</p>
      </div>
      <ol className="sidebar-scroll min-h-0 flex-1 space-y-1.5 overflow-y-auto px-3 pb-3" aria-label="Sidebar sections">
        <li className="flex items-center gap-2 rounded-xl border border-dashed border-line px-3 py-2.5 text-sm text-ink-mute">
          <LayoutDashboard className="h-4 w-4 shrink-0" /><span className="min-w-0 flex-1 truncate font-medium">{first.title}</span><span className="text-[10px] uppercase tracking-wider">Always first</span>
        </li>
        {order.map((id, i) => {
          const sec = byId.get(id);
          if (!sec) return null;
          return (
            <Fragment key={id}>
            <li draggable onDragStart={(e) => { setDragging(id); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', id); }}
              onDragEnd={() => setDragging(null)}
              onDragOver={(e) => { e.preventDefault(); if (dragging && dragging !== id) { const from = order.indexOf(dragging); if (from >= 0) move(from, i); } }}
              onDrop={(e) => { e.preventDefault(); setDragging(null); }}
              className={cn('flex items-center gap-2 rounded-xl border bg-surface px-2 py-2 text-sm transition', dragging === id ? 'border-brand-300 opacity-60 shadow-lift' : 'border-line')}>
              <span className="flex h-8 w-6 shrink-0 cursor-grab items-center justify-center text-ink-mute active:cursor-grabbing" aria-hidden><GripVertical className="h-4 w-4" /></span>
              <span className="min-w-0 flex-1">
                <span className="block truncate font-medium text-heading">{sec.title}</span>
                {sec.items.length > 1 && onSaveItems ? (
                  <button type="button" aria-expanded={expanded === id} onClick={() => setExpanded(expanded === id ? null : id)}
                    className="block max-w-full truncate text-left text-[11px] font-semibold text-rust hover:underline">{expanded === id ? 'Done arranging items' : `Arrange ${sec.items.length} items`}</button>
                ) : <span className="block truncate text-[11px] text-ink-mute">{sec.items.map((x) => x.label).join(' · ')}</span>}
              </span>
              <button type="button" aria-label={`Move ${sec.title} up`} disabled={i === 0} onClick={() => move(i, i - 1)}
                className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg text-ink-mute hover:bg-canvas hover:text-heading disabled:opacity-30 focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300 md:h-8 md:w-8"><ChevronUp className="h-4 w-4" /></button>
              <button type="button" aria-label={`Move ${sec.title} down`} disabled={i === order.length - 1} onClick={() => move(i, i + 1)}
                className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg text-ink-mute hover:bg-canvas hover:text-heading disabled:opacity-30 focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300 md:h-8 md:w-8"><ChevronDown className="h-4 w-4" /></button>
            </li>
            {expanded === id && (
              <li className="ml-2">
                <ol className="space-y-1" aria-label={`${sec.title} items`}>
                  {(items[id] ?? []).map((key, j, list) => {
                    const it = sec.items.find((x) => x.to === key);
                    if (!it) return null;
                    return (
                      <li key={key} draggable onDragStart={(e) => { e.stopPropagation(); setDragItem(key); e.dataTransfer.effectAllowed = 'move'; }}
                        onDragEnd={() => setDragItem(null)}
                        onDragOver={(e) => { e.preventDefault(); e.stopPropagation(); if (dragItem && dragItem !== key) { const from = list.indexOf(dragItem); if (from >= 0) moveItem(id, from, j); } }}
                        onDrop={(e) => { e.preventDefault(); e.stopPropagation(); setDragItem(null); }}
                        className={cn('flex items-center gap-1 rounded-lg border bg-surface py-1 pl-1.5 pr-0.5 text-[13px]', dragItem === key ? 'border-brand-300 opacity-60' : 'border-line')}>
                        <GripVertical className="h-3.5 w-3.5 shrink-0 cursor-grab text-ink-mute" aria-hidden />
                        <span className="min-w-0 flex-1 truncate text-heading">{it.label}</span>
                        <button type="button" aria-label={`Move ${it.label} up`} disabled={j === 0} onClick={() => moveItem(id, j, j - 1)}
                          className="flex h-8 w-7 shrink-0 items-center justify-center rounded-md text-ink-mute hover:bg-canvas disabled:opacity-30"><ChevronUp className="h-3.5 w-3.5" /></button>
                        <button type="button" aria-label={`Move ${it.label} down`} disabled={j === list.length - 1} onClick={() => moveItem(id, j, j + 1)}
                          className="flex h-8 w-7 shrink-0 items-center justify-center rounded-md text-ink-mute hover:bg-canvas disabled:opacity-30"><ChevronDown className="h-3.5 w-3.5" /></button>
                      </li>
                    );
                  })}
                </ol>
              </li>
            )}
            </Fragment>
          );
        })}
      </ol>
      {error && <p className="px-5 pb-2 text-xs text-red-600" role="alert">{error}</p>}
      <div className="shrink-0 space-y-2 border-t border-line px-3 py-3">
        <div className="flex gap-2">
          <button type="button" disabled={busy} onClick={onDone}
            className="flex-1 rounded-xl border border-line px-3 py-2 text-sm font-semibold text-heading hover:bg-canvas focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300">Cancel</button>
          <button type="button" disabled={busy} onClick={() => void finish(order)}
            className="flex-1 rounded-xl bg-gradient-to-r from-brand to-rust px-3 py-2 text-sm font-semibold text-white disabled:opacity-60 focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300">{busy ? 'Saving…' : 'Save layout'}</button>
        </div>
        <button type="button" disabled={busy} onClick={() => void finish(null)}
          className="w-full rounded-xl px-3 py-1.5 text-xs font-semibold text-ink-mute hover:text-rust focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300">Reset to default</button>
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ shell pieces

type SharedProps = Omit<ContentProps, 'collapsed' | 'onClose' | 'closedSections' | 'onToggleSection'>;

/** Fixed sidebar for tablet (rail) and desktop (collapsible). */
export function DesktopSidebar({ shared, prefs, onOpenDrawer }: { shared: SharedProps; prefs: ReturnType<typeof useSidebarPrefs>; onOpenDrawer: () => void }) {
  const isDesktop = useMediaQuery('(min-width: 1024px)');
  const [closedSections, setClosedSections] = useState<string[]>([]);
  // Tablet always shows the rail; desktop follows the saved choice.
  const collapsed = isDesktop ? prefs.collapsed : true;

  // Keyboard shortcut: Ctrl/⌘ + B toggles the sidebar on desktop.
  useEffect(() => {
    if (!isDesktop) return;
    const h = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement | null;
      if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
      if ((e.metaKey || e.ctrlKey) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'b') {
        e.preventDefault();
        prefs.update({ collapsed: !prefs.collapsed });
      }
    };
    window.addEventListener('keydown', h);
    return () => window.removeEventListener('keydown', h);
  }, [isDesktop, prefs]);

  const width = collapsed ? SIDEBAR_RAIL : SIDEBAR_EXPANDED;

  return (
    <aside
        style={{ width }}
        className="fixed inset-y-0 left-0 z-30 hidden border-r border-line bg-surface transition-[width] duration-300 ease-[cubic-bezier(.2,.8,.2,1)] md:block"
        aria-label="Sidebar"
      >
        <SidebarContent
          {...shared}
          collapsed={collapsed}
          closedSections={closedSections}
          onToggleSection={(id) => setClosedSections((c) => (c.includes(id) ? c.filter((x) => x !== id) : [...c, id]))}
        />
        {/* Round toggle on the sidebar edge (stays put while the width animates). */}
        <Tooltip content={collapsed ? 'Expand sidebar' : 'Collapse sidebar'} side="right">
          <button
            type="button"
            onClick={() => {
              if (isDesktop) prefs.update({ collapsed: !prefs.collapsed });
              else onOpenDrawer();
            }}
            aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
            aria-expanded={!collapsed}
            className="absolute -right-3.5 top-[24px] z-10 flex h-7 w-7 items-center justify-center rounded-full border border-line bg-surface text-ink-mute shadow-sm transition hover:border-rust hover:text-rust focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300"
          >
            <ChevronLeft className={cn('h-4 w-4 transition-transform duration-300', collapsed && 'rotate-180')} />
          </button>
        </Tooltip>
    </aside>
  );
}

/** Slide-out navigation for phones (and the full menu on tablets). */
export function MobileDrawer({ open, onClose, shared }: { open: boolean; onClose: () => void; shared: SharedProps }) {
  const [closedSections, setClosedSections] = useState<string[]>([]);
  useEffect(() => {
    if (!open) return;
    const h = (e: KeyboardEvent) => e.key === 'Escape' && onClose();
    window.addEventListener('keydown', h);
    const unlock = lockScroll();
    return () => {
      window.removeEventListener('keydown', h);
      unlock();
    };
  }, [open, onClose]);
  if (!open) return null;
  return (
    <div className="fixed inset-0 z-50 lg:hidden">
      <div className="absolute inset-0 animate-fade-in bg-navy/40 backdrop-blur-[2px] dark:bg-black/60" onClick={onClose} aria-hidden />
      <FocusScope trapped loop asChild>
        <aside role="dialog" aria-modal="true" aria-label="Navigation menu" className="absolute inset-y-0 left-0 w-[min(300px,86vw)] animate-slide-in-left bg-surface shadow-2xl">
          <SidebarContent
            {...shared}
            collapsed={false}
            onClose={onClose}
            closedSections={closedSections}
            onToggleSection={(id) => setClosedSections((c) => (c.includes(id) ? c.filter((x) => x !== id) : [...c, id]))}
          />
        </aside>
      </FocusScope>
    </div>
  );
}
