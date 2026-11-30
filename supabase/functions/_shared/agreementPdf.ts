// Partnership Agreement PDFs (partner-registration function).
//
// fillAgreement: the approved template with the Partner's particulars filled in. Only the placeholder
// areas listed in the template's layout are changed — every clause, page and the SSI signatory block
// stay exactly as approved. The Partner paragraph is redrawn with the template's exact wording and the
// values inserted (shrunk to fit its original area), the SSI signature date is left blank until SSI
// countersigns, and Annexure A pages are appended when supplied. Each page carries a small reference
// line (registration, template version, page n of N) so a signed copy can be matched to its version.
//
// inspectPdf: checks an uploaded PDF before it is accepted (real PDF, not encrypted, no scripts,
// launch actions or embedded files, page count).
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFRawStream, PDFStream, StandardFonts, decodePDFRawStream, rgb, type PDFFont, type PDFPage } from 'npm:pdf-lib@1.17.1';
import fontkit from 'npm:@pdf-lib/fontkit@1.1.1';
import { CALADEA_BOLD, CALADEA_REGULAR } from './agreementFonts.ts';

export interface Particulars {
  companyName: string;
  countryState: string;
  address: string;
  representativeName: string;
  representativeDesignation: string;
  /** ISO date (YYYY-MM-DD) of the agreement. */
  agreementDate: string;
  reference: string;
  templateLabel: string;
}

/** Placeholder areas of a known template, in PDF points (origin bottom-left). */
export interface AgreementLayout {
  id: string;
  pages: number;
  dateBox: { page: number; x: number; y: number; w: number; h: number };
  partnerParagraph: { page: number; x: number; y: number; w: number; h: number; size: number; leading: number };
  ssiDateBox: { page: number; x: number; y: number; w: number; h: number };
  /** The whole SSI "Date: …" line of the template (label + historical date), rewritten as "Date:" + the countersign date. */
  ssiDateLine?: { page: number; x: number; y: number; w: number; h: number; labelX: number; labelY: number };
  partnerBlock: { page: number; signatory: [number, number]; company: [number, number]; designation: [number, number]; right: number };
  /** Where uploaded signature images and the partner's signing date go (measured; next to "Signature & Seal"). */
  partnerSignature: { page: number; x: number; y: number; w: number; h: number };
  partnerDate: { page: number; x: number; y: number };
  ssiSignature: { page: number; x: number; y: number; w: number; h: number };
  /** The template's own SSI signatory lines ("Name: …", "Designation: …"), replaced by the countersigning person's. */
  ssiSignatoryLines?: { page: number; x: number; nameY: number; designationY: number; w: number; size: number };
}

// "MEMORANDUM OF UNDERSTANDING / STRATEGIC RECRUITMENT PARTNER AGREEMENT" — Domestic, 13 pages
// (measured from the supplied PDF). A different template needs its own measured layout.
export const LAYOUTS: Record<string, AgreementLayout> = {
  ssi_domestic_v1: {
    id: 'ssi_domestic_v1',
    pages: 13,
    dateBox: { page: 0, x: 205, y: 552, w: 123, h: 19 },
    partnerParagraph: { page: 0, x: 51, y: 262, w: 492, h: 101, size: 11.2, leading: 19.9 },
    ssiDateBox: { page: 12, x: 80.5, y: 289, w: 75, h: 18 },
    ssiDateLine: { page: 12, x: 50, y: 289, w: 120, h: 16, labelX: 53, labelY: 294 },
    partnerBlock: { page: 12, signatory: [174, 194.2], company: [145, 176.6], designation: [124, 159.6], right: 540 },
    // "Signature & Seal" labels: SSI at (52.5, 258.8), Partner at (52.5, 107.0); Partner "Date:" at (52.5, 141.6).
    partnerSignature: { page: 12, x: 150, y: 96, w: 180, h: 42 },
    partnerDate: { page: 12, x: 84, y: 141.6 },
    ssiSignature: { page: 12, x: 150, y: 248, w: 180, h: 42 },
    // "Name: Abhirami AG" at (52.5, 323.1) and "Designation: Chief Business Officer" at (52.5, 308.1), 11.2 pt.
    ssiSignatoryLines: { page: 12, x: 52.5, nameY: 323.1, designationY: 308.1, w: 300, size: 11.2 },
  },
};

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const ordinal = (n: number) => (n % 100 >= 11 && n % 100 <= 13 ? 'th' : ['th', 'st', 'nd', 'rd'][n % 10] ?? 'th');

/** Text the standard PDF fonts can draw (anything else becomes "?"), on one line. */
export function encodable(font: PDFFont, s: string): string {
  let out = '';
  for (const ch of String(s ?? '').replace(/\s+/g, ' ').trim()) {
    try { font.encodeText(ch); out += ch; } catch { out += '?'; }
  }
  return out;
}

type Run = { text: string; bold: boolean };

/** Word-wraps runs of normal / bold text into lines no wider than `width`. */
export function wrapRuns(runs: Run[], fonts: { normal: PDFFont; bold: PDFFont }, size: number, width: number): Run[][] {
  const words: Run[] = [];
  for (const r of runs) for (const w of r.text.split(/(?<=\s)/)) if (w) words.push({ text: w, bold: r.bold });
  const lines: Run[][] = [];
  let line: Run[] = [];
  let lw = 0;
  const wOf = (r: Run) => (r.bold ? fonts.bold : fonts.normal).widthOfTextAtSize(r.text, size);
  for (const w of words) {
    const ww = wOf({ text: w.text.trimEnd(), bold: w.bold });
    if (line.length && lw + ww > width) { lines.push(line); line = []; lw = 0; }
    line.push(w);
    lw += wOf(w);
  }
  if (line.length) lines.push(line);
  return lines;
}

const b64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

/** Caladea (metric twin of the template's Cambria) for inserted text; Times if it cannot be embedded. */
async function agreementFonts(doc: PDFDocument): Promise<{ normal: PDFFont; bold: PDFFont }> {
  try {
    doc.registerFontkit(fontkit);
    return { normal: await doc.embedFont(b64(CALADEA_REGULAR), { subset: true }), bold: await doc.embedFont(b64(CALADEA_BOLD), { subset: true }) };
  } catch {
    return { normal: await doc.embedFont(StandardFonts.TimesRoman), bold: await doc.embedFont(StandardFonts.TimesRomanBold) };
  }
}

type Box = { x: number; y: number; w: number; h: number };
/**
 * Removes the template's own text inside the given areas of a page (placeholders such as
 * "[PARTNER COMPANY NAME]", the historical date, the fixed SSI signatory lines), so the final PDF contains
 * only the inserted values — nothing hidden underneath, and no white boxes over the letterhead watermark.
 * A text object is removed when its starting point lies in an area. Returns how many were removed.
 */
export function stripText(doc: PDFDocument, pageIndex: number, boxes: Box[]): number {
  const page = doc.getPages()[pageIndex];
  const node = page.node;
  const raw = node.get(PDFName.of('Contents'));
  const target = raw ? doc.context.lookup(raw) : undefined;
  const streams: PDFRawStream[] = target instanceof PDFArray ? target.asArray().map((r) => doc.context.lookup(r) as PDFRawStream)
    : target instanceof PDFRawStream ? [target] : [];
  if (!streams.length || streams.some((x) => !(x instanceof PDFRawStream))) return 0;
  const dec = new TextDecoder('latin1');
  const text = streams.map((x) => dec.decode(decodePDFRawStream(x).decode())).join('\n');
  let removed = 0;
  const inside = (x: number, y: number) => boxes.some((b) => x >= b.x - 1 && x <= b.x + b.w && y >= b.y - 1 && y <= b.y + b.h);
  const TM = /(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+Tm\b/g;
  const blank = (seg: string) =>
    // TJ arrays: strings may contain "[" / "]" (e.g. "[PARTNER COMPANY NAME]"), so match string by string.
    seg.replace(/\[(?:\s*(?:\((?:[^()\\]|\\[\s\S])*\)|<[0-9A-Fa-f\s]*>|-?[\d.]+))*\s*\]\s*TJ/g, '[] TJ')
      .replace(/\((?:[^()\\]|\\[\s\S])*\)\s*Tj/g, '() Tj').replace(/<[0-9A-Fa-f\s]*>\s*Tj/g, '<> Tj');
  // Each text object is split at its positioning operators (Tm): only the parts that start inside an area are blanked.
  const out = text.replace(/\bBT\b[\s\S]*?\bET\b/g, (blk) => {
    const marks = [...blk.matchAll(TM)];
    if (!marks.length) return blk;
    let res = blk.slice(0, marks[0].index! + marks[0][0].length);
    marks.forEach((m, i) => {
      const from = m.index! + m[0].length;
      const to = i + 1 < marks.length ? marks[i + 1].index! + marks[i + 1][0].length : blk.length;
      const seg = blk.slice(from, i + 1 < marks.length ? marks[i + 1].index! : blk.length);
      const tail = i + 1 < marks.length ? blk.slice(marks[i + 1].index!, to) : '';
      if (inside(Number(m[5]), Number(m[6]))) {
        const b2 = blank(seg);
        if (b2 !== seg) removed++;
        res += b2 + tail;
      } else res += seg + tail;
    });
    return res;
  });
  if (!removed) return 0;
  const bytes = Uint8Array.from(out, (c) => c.charCodeAt(0) & 0xff);
  node.set(PDFName.of('Contents'), doc.context.register(doc.context.flateStream(bytes)));
  return removed;
}

function whiteOut(page: PDFPage, b: { x: number; y: number; w: number; h: number }) {
  page.drawRectangle({ x: b.x, y: b.y, width: b.w, height: b.h, color: rgb(1, 1, 1) });
}

function drawFitted(page: PDFPage, font: PDFFont, text: string, x: number, y: number, maxWidth: number, size = 11.2, min = 6.5) {
  let s = size;
  while (s > min && font.widthOfTextAtSize(text, s) > maxWidth) s -= 0.25;
  page.drawText(text, { x, y, size: s, font, color: rgb(0.08, 0.08, 0.08) });
}

export async function fillAgreement(template: Uint8Array, p: Particulars, layoutId: string, annexure?: Uint8Array | null): Promise<{ bytes: Uint8Array; pages: number }> {
  const layout = LAYOUTS[layoutId];
  if (!layout) throw new Error('LAYOUT_UNKNOWN');
  const doc = await PDFDocument.load(template);
  if (doc.getPageCount() !== layout.pages) throw new Error('TEMPLATE_LAYOUT_MISMATCH');
  const { normal, bold } = await agreementFonts(doc);
  const small = await doc.embedFont(StandardFonts.Helvetica);
  const pages = doc.getPages();
  // Remove the template's placeholder text first (before anything is drawn on those pages).
  const stripped = {
    date: stripText(doc, layout.dateBox.page, [layout.dateBox]) > 0,
    para: stripText(doc, layout.partnerParagraph.page, [layout.partnerParagraph]) > 0,
    ssiDate: layout.ssiDateLine ? stripText(doc, layout.ssiDateLine.page, [layout.ssiDateLine]) > 0 : false,
  };

  // Effective date: "<d><th> day of <Month> <yyyy>"
  const [yy, mm, dd] = p.agreementDate.split('-').map(Number);
  if (!yy || !mm || !dd) throw new Error('DATE_INVALID');
  {
    const b = layout.dateBox;
    const pg = pages[b.page];
    // The template's date shares a text run with the sentence before it, so its first digit can only be covered;
    // this area is plain white (no watermark there).
    whiteOut(pg, b);
    drawFitted(pg, normal, `${dd}${ordinal(dd)} day of ${MONTHS[mm - 1]} ${yy}`, b.x + 2, b.y + 4, b.w - 4);
  }

  // Partner paragraph: the template's exact words, with the particulars in bold.
  {
    const b = layout.partnerParagraph;
    const pg = pages[b.page];
    const v = (s: string) => encodable(bold, s);
    const runs: Run[] = [
      { text: v(p.companyName), bold: true },  // exactly as registered (final spec)
      { text: ', a company/firm duly organized and existing under the applicable laws of ', bold: false },
      { text: v(p.countryState), bold: true },
      { text: ', having its principal office at ', bold: false },
      { text: v(p.address), bold: true },
      { text: ', represented herein by ', bold: false },
      { text: v(`${p.representativeName}, ${p.representativeDesignation}`), bold: true },
      { text: ' (hereinafter referred to as the “Partner” or party “B”), which expression shall unless repugnant to the context or meaning thereof include its successors, legal representatives, and permitted assigns.', bold: false },
    ];
    let size = b.size;
    let leading = b.leading;
    let lines = wrapRuns(runs, { normal, bold }, size, b.w);
    while (lines.length * leading > b.h && size > 7) {
      size -= 0.25;
      leading = size * (b.leading / b.size);
      lines = wrapRuns(runs, { normal, bold }, size, b.w);
    }
    if (lines.length * leading > b.h) throw new Error('PARTICULARS_TOO_LONG');
    if (!stripped.para) whiteOut(pg, b);
    let y = b.y + b.h - size - 2;
    for (const line of lines) {
      let x = b.x + 1;
      line.forEach((r, i) => {
        const t = i === line.length - 1 ? r.text.trimEnd() : r.text;
        const f = r.bold ? bold : normal;
        pg.drawText(t, { x, y, size, font: f, color: rgb(0.08, 0.08, 0.08) });
        x += f.widthOfTextAtSize(t, size);
      });
      y -= leading;
    }
  }

  // SSI signature date: blank until SSI countersigns (the template's historical date is removed).
  if (layout.ssiDateLine && stripped.ssiDate) {
    pages[layout.ssiDateLine.page].drawText('Date:', { x: layout.ssiDateLine.labelX, y: layout.ssiDateLine.labelY, size: 11.2, font: normal, color: rgb(0.08, 0.08, 0.08) });
  } else whiteOut(pages[layout.ssiDateBox.page], layout.ssiDateBox);

  // Partner signature block: name, company and designation (the date is left for the signer).
  {
    const b = layout.partnerBlock;
    const pg = pages[b.page];
    drawFitted(pg, normal, encodable(normal, p.representativeName), b.signatory[0], b.signatory[1], b.right - b.signatory[0]);
    drawFitted(pg, normal, encodable(normal, p.companyName), b.company[0], b.company[1], b.right - b.company[0]);
    drawFitted(pg, normal, encodable(normal, p.representativeDesignation), b.designation[0], b.designation[1], b.right - b.designation[0]);
  }

  if (annexure) {
    const ann = await PDFDocument.load(annexure);
    const copied = await doc.copyPages(ann, ann.getPageIndices());
    copied.forEach((pg) => doc.addPage(pg));
  }

  const total = doc.getPageCount();
  doc.getPages().forEach((pg, i) => {
    pg.drawText(encodable(small, `${p.reference} · ${p.templateLabel} · page ${i + 1} of ${total}`), { x: 52, y: 47, size: 6.5, font: small, color: rgb(0.45, 0.5, 0.52) });
  });
  doc.setTitle(`SSI GLOBAL Partnership Agreement — ${encodable(small, p.companyName)}`);
  doc.setProducer('SSI GLOBAL Portal');
  doc.setCreationDate(new Date());
  return { bytes: await doc.save(), pages: total };
}

/** Problems with an uploaded PDF; empty when it can be accepted. */
export async function inspectPdf(bytes: Uint8Array): Promise<{ problems: string[]; pages: number }> {
  if (bytes.length < 8 || new TextDecoder().decode(bytes.slice(0, 5)) !== '%PDF-') return { problems: ['This is not a PDF file.'], pages: 0 };
  const problems: string[] = [];
  const active = 'The PDF contains scripts, attachments or interactive content. Save it as a plain PDF (Print → Save as PDF) and upload again.';
  if (/\/(JavaScript|JS|Launch|EmbeddedFile|RichMedia|XFA)\b/.test(new TextDecoder('latin1').decode(bytes))) problems.push(active);
  let pages = 0;
  try {
    const doc = await PDFDocument.load(bytes, { updateMetadata: false });
    pages = doc.getPageCount();
    if (pages === 0) problems.push('The PDF has no pages.');
    // Objects inside compressed object streams are only visible once parsed.
    const risky = ['JavaScript', 'JS', 'Launch', 'EmbeddedFile', 'EmbeddedFiles', 'RichMedia', 'XFA'].map((n) => PDFName.of(n));
    const isRisky = (d: PDFDict) => risky.some((k) => d.has(k)) || d.get(PDFName.of('S')) === PDFName.of('JavaScript') || d.get(PDFName.of('S')) === PDFName.of('Launch');
    for (const [, obj] of doc.context.enumerateIndirectObjects()) {
      const dict = obj instanceof PDFDict ? obj : obj instanceof PDFStream ? obj.dict : null;
      if (dict && isRisky(dict)) { if (!problems.includes(active)) problems.push(active); break; }
    }
  } catch (e) {
    problems.push(String(e).includes('encrypted') ? 'The PDF is password-protected. Upload a copy without a password.' : 'The PDF could not be read. It may be damaged — scan or save it again.');
  }
  return { problems, pages };
}

export async function sha256(bytes: Uint8Array): Promise<string> {
  const h = await crypto.subtle.digest('SHA-256', bytes as Uint8Array<ArrayBuffer>);
  return [...new Uint8Array(h)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/** Image kind of an uploaded signature (PNG or JPEG only, by content). */
export function signatureImageKind(bytes: Uint8Array): 'png' | 'jpg' | null {
  // A complete image only: a truncated / malformed file can stall the PDF library.
  const tail = new TextDecoder('latin1').decode(bytes.subarray(Math.max(0, bytes.length - 16)));
  if (bytes.length > 57 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47
      && new TextDecoder('latin1').decode(bytes.subarray(12, 16)) === 'IHDR' && tail.includes('IEND')) return 'png';
  if (bytes.length > 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff
      && [...bytes.subarray(Math.max(0, bytes.length - 16))].some((b, i, a) => b === 0xff && a[i + 1] === 0xd9)) return 'jpg';
  return null;
}

const longDate = (iso: string) => {
  const [y, m, d] = iso.split('-').map(Number);
  return `${d}${ordinal(d)} ${MONTHS[m - 1]} ${y}`;
};

/**
 * Stamps a signature image onto an agreement generated from a measured layout — the partner's (with the
 * signing date next to "Date:") or SSI GLOBAL's countersignature (with the SSI date). Nothing else in
 * the document changes; the image is scaled to fit its box, keeping its proportions.
 */
export async function stampSignature(agreement: Uint8Array, layoutId: string, who: 'partner' | 'ssi', image: Uint8Array, dateIso: string,
                                     signatory?: { name: string; designation: string }): Promise<{ bytes: Uint8Array; pages: number }> {
  const layout = LAYOUTS[layoutId];
  if (!layout) throw new Error('UNKNOWN_LAYOUT');
  const kind = signatureImageKind(image);
  if (!kind) throw new Error('NOT_AN_IMAGE');
  const doc = await PDFDocument.load(agreement);
  // SSI countersign: remove what the new text replaces before anything is drawn on the page.
  let ssiDateGone = false;
  const linesGone: boolean[] = [];
  if (who === 'ssi') {
    const lay = LAYOUTS[layoutId];
    if (lay) {
      ssiDateGone = stripText(doc, lay.ssiDateBox.page, [lay.ssiDateBox]) > 0;
      const l = lay.ssiSignatoryLines;
      if (l && signatory) for (const y of [l.nameY, l.designationY]) linesGone.push(stripText(doc, l.page, [{ x: l.x - 1, y: y - 3.5, w: l.w, h: l.size + 3.5 }]) > 0);
    }
  }
  const img = kind === 'png' ? await doc.embedPng(image) : await doc.embedJpg(image);
  const box = who === 'partner' ? layout.partnerSignature : layout.ssiSignature;
  const page = doc.getPages()[box.page];
  const scale = Math.min(box.w / img.width, box.h / img.height, 1);
  const w = img.width * scale, h = img.height * scale;
  page.drawImage(img, { x: box.x, y: box.y + (box.h - h) / 2, width: w, height: h });
  const font = (await agreementFonts(doc)).normal;
  if (who === 'partner') {
    page.drawText(longDate(dateIso), { x: layout.partnerDate.x, y: layout.partnerDate.y, size: 11.2, font, color: rgb(0.08, 0.08, 0.08) });
  } else {
    const b = layout.ssiDateBox;
    // Older generated copies still carry the template's date there: remove it (or cover it) first.
    if (!ssiDateGone && !layout.ssiDateLine) whiteOut(doc.getPages()[b.page], b);
    // "Date:" stays; the value goes where the template's own date was.
    drawFitted(doc.getPages()[b.page], font, longDate(dateIso), b.x + 3, b.y + 5, b.w + 90);
    // The authorised signatory who countersigned (name and designation entered at approval).
    const l = layout.ssiSignatoryLines;
    if (l && signatory) {
      const pg = doc.getPages()[l.page];
      ([[l.nameY, 'Name', signatory.name], [l.designationY, 'Designation', signatory.designation]] as const).forEach(([y, label, value], i) => {
        const line = { x: l.x - 1, y: y - 3.5, w: l.w, h: l.size + 3.5 };
        if (!linesGone[i]) whiteOut(pg, line);
        drawFitted(pg, font, encodable(font, `${label}: ${value}`), l.x, y, l.w - 2, l.size);
      });
    }
  }
  const bytes = await doc.save();
  return { bytes, pages: doc.getPageCount() };
}
