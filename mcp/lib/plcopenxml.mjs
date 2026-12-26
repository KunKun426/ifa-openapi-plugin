// Zero-dependency IEC 61131-3 PLCopen XML (tc6_0201) builder, inspector, and differ.
// Targets compatibility with iFA Evolution's local tc6_xml_v201.xsd and GetPlcNodeItemsToXml output.

const TC6_NS = 'http://www.plcopen.org/xml/tc6_0201';
const XHTML_NS = 'http://www.w3.org/1999/xhtml';

const ELEMENTARY_TYPES = new Set([
  'BOOL', 'BYTE', 'WORD', 'DWORD', 'LWORD',
  'SINT', 'INT', 'DINT', 'LINT',
  'USINT', 'UINT', 'UDINT', 'ULINT',
  'REAL', 'LREAL', 'TIME', 'DATE', 'DT', 'TOD', 'STRING', 'WSTRING',
]);

function escXml(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function renderTypeRef(typeName, indent = '              ') {
  const t = String(typeName || 'BOOL').trim();
  const upper = t.toUpperCase();
  if (ELEMENTARY_TYPES.has(upper)) {
    if (upper === 'STRING' || upper === 'WSTRING') {
      return `${indent}<${upper.toLowerCase()} />`;
    }
    return `${indent}<${upper} />`;
  }
  const strMatch = /^(W?STRING)\s*\[\s*(\d+)\s*\]$/i.exec(t);
  if (strMatch) {
    return `${indent}<${strMatch[1].toLowerCase()} length="${strMatch[2]}" />`;
  }
  const arrMatch = /^ARRAY\s*\[\s*(-?\d+)\s*\.\.\s*(-?\d+)\s*\]\s*OF\s+(.+)$/i.exec(t);
  if (arrMatch) {
    return [
      `${indent}<array>`,
      `${indent}  <dimension lower="${arrMatch[1]}" upper="${arrMatch[2]}" />`,
      `${indent}  <baseType>`,
      renderTypeRef(arrMatch[3].trim(), `${indent}    `),
      `${indent}  </baseType>`,
      `${indent}</array>`,
    ].join('\n');
  }
  return `${indent}<derived name="${escXml(t)}" />`;
}

function renderVariableList(tagName, vars, indent = '        ') {
  if (!Array.isArray(vars) || vars.length === 0) return '';
  const lines = [`${indent}<${tagName}>`];
  for (const v of vars) {
    lines.push(`${indent}  <variable name="${escXml(v.name)}">`);
    lines.push(`${indent}    <type>`);
    lines.push(renderTypeRef(v.type, `${indent}      `));
    lines.push(`${indent}    </type>`);
    if (v.initialValue !== undefined && v.initialValue !== null && v.initialValue !== '') {
      lines.push(`${indent}    <initialValue><simpleValue value="${escXml(v.initialValue)}" /></initialValue>`);
    }
    if (v.comment) {
      lines.push(`${indent}    <documentation><xhtml xmlns="${XHTML_NS}">${escXml(v.comment)}</xhtml></documentation>`);
    }
    lines.push(`${indent}  </variable>`);
  }
  lines.push(`${indent}</${tagName}>`);
  return lines.join('\n');
}

function renderDataType(dt) {
  const name = escXml(dt.name);
  const kind = String(dt.kind || 'struct').toLowerCase();
  const lines = [`      <dataType name="${name}">`, '        <baseType>'];
  if (kind === 'struct') {
    lines.push('          <struct>');
    for (const f of dt.fields || []) {
      lines.push(`            <variable name="${escXml(f.name)}">`);
      lines.push('              <type>');
      lines.push(renderTypeRef(f.type, '                '));
      lines.push('              </type>');
      if (f.initialValue !== undefined && f.initialValue !== '') {
        lines.push(`              <initialValue><simpleValue value="${escXml(f.initialValue)}" /></initialValue>`);
      }
      lines.push('            </variable>');
    }
    lines.push('          </struct>');
  } else if (kind === 'enum') {
    lines.push('          <enum>', '            <values>');
    for (const val of dt.values || []) {
      const valAttr = val.value !== undefined && val.value !== '' ? ` value="${escXml(val.value)}"` : '';
      lines.push(`              <value name="${escXml(val.name)}"${valAttr} />`);
    }
    lines.push('            </values>', '          </enum>');
  } else if (kind === 'alias') {
    lines.push(renderTypeRef(dt.baseType || 'INT', '          '));
  } else {
    throw new Error(`Unsupported dataType kind '${dt.kind}' (expected struct, enum, or alias)`);
  }
  lines.push('        </baseType>');
  if (dt.comment) {
    lines.push(`        <documentation><xhtml xmlns="${XHTML_NS}">${escXml(dt.comment)}</xhtml></documentation>`);
  }
  lines.push('      </dataType>');
  return lines.join('\n');
}

function renderLdBody(ldRungs = []) {
  const lines = ['        <body>', '          <LD>'];
  let id = 1;
  let y = 20;
  for (const rung of ldRungs) {
    const railIn = id++;
    lines.push(`            <leftPowerRail localId="${railIn}"><position x="0" y="${y}" /><connectionPointOut><relPosition x="0" y="0" /></connectionPointOut></leftPowerRail>`);
    let prevId = railIn;
    let x = 100;
    for (const ct of rung.contacts || []) {
      const cid = id++;
      const neg = ct.negated ? 'true' : 'false';
      lines.push(
        `            <contact localId="${cid}" negated="${neg}"><position x="${x}" y="${y}" />` +
        `<connectionPointIn><relPosition x="0" y="0" /><connection refLocalId="${prevId}" /></connectionPointIn>` +
        `<connectionPointOut><relPosition x="20" y="0" /></connectionPointOut>` +
        `<variable>${escXml(ct.variable || ct.var || '')}</variable></contact>`
      );
      prevId = cid;
      x += 120;
    }
    const coil = rung.coil;
    if (coil) {
      const coilId = id++;
      const neg = coil.negated ? 'true' : 'false';
      const storage = coil.storage ? ` storage="${escXml(coil.storage)}"` : '';
      lines.push(
        `            <coil localId="${coilId}" negated="${neg}"${storage}><position x="${x}" y="${y}" />` +
        `<connectionPointIn><relPosition x="0" y="0" /><connection refLocalId="${prevId}" /></connectionPointIn>` +
        `<connectionPointOut><relPosition x="20" y="0" /></connectionPointOut>` +
        `<variable>${escXml(coil.variable || coil.var || '')}</variable></coil>`
      );
      prevId = coilId;
      x += 120;
    }
    const railOut = id++;
    lines.push(
      `            <rightPowerRail localId="${railOut}"><position x="${x}" y="${y}" />` +
      `<connectionPointIn><relPosition x="0" y="0" /><connection refLocalId="${prevId}" /></connectionPointIn></rightPowerRail>`
    );
    y += 80;
  }
  lines.push('          </LD>', '        </body>');
  return lines;
}

function renderPou(pou) {
  const pouType = String(pou.pouType || 'program');
  const lines = [`      <pou name="${escXml(pou.name)}" pouType="${escXml(pouType)}">`];
  const hasIface =
    (pou.inputVars && pou.inputVars.length) ||
    (pou.outputVars && pou.outputVars.length) ||
    (pou.inOutVars && pou.inOutVars.length) ||
    (pou.localVars && pou.localVars.length) ||
    pou.returnType;

  lines.push('        <interface>');
  if (hasIface) {
    if (pou.returnType) {
      lines.push('          <returnType>');
      lines.push(renderTypeRef(pou.returnType, '            '));
      lines.push('          </returnType>');
    }
    const sections = [
      ['inputVars', pou.inputVars],
      ['outputVars', pou.outputVars],
      ['inOutVars', pou.inOutVars],
      ['localVars', pou.localVars],
    ];
    for (const [tag, list] of sections) {
      const block = renderVariableList(tag, list, '          ');
      if (block) lines.push(block);
    }
  }
  lines.push('        </interface>');
  if (Array.isArray(pou.ldRungs) && pou.ldRungs.length > 0) {
    lines.push(...renderLdBody(pou.ldRungs));
  } else {
    lines.push('        <body>', '          <ST>');
    lines.push(`            <xhtml xmlns="${XHTML_NS}">${escXml(pou.stBody || '')}</xhtml>`);
    lines.push('          </ST>', '        </body>');
  }
  if (pou.comment) {
    lines.push(`        <documentation><xhtml xmlns="${XHTML_NS}">${escXml(pou.comment)}</xhtml></documentation>`);
  }
  lines.push('      </pou>');
  return lines.join('\n');
}

export function buildPlcOpenXml({
  projectName = 'IfaProject',
  productName = 'ifa-openapi-plugin',
  productVersion = '0.18.0',
  companyName = 'Independent Open-Source Tool',
  author = '',
  creationDateTime = new Date().toISOString().replace(/\.\d{3}Z$/, ''),
  dataTypes = [],
  pous = [],
  globalVars = [],
} = {}) {
  const lines = [
    '<?xml version="1.0" encoding="utf-8"?>',
    `<project xmlns="${TC6_NS}">`,
    `  <fileHeader companyName="${escXml(companyName)}" productName="${escXml(productName)}" productVersion="${escXml(productVersion)}" creationDateTime="${escXml(creationDateTime)}" />`,
    `  <contentHeader name="${escXml(projectName)}"${author ? ` author="${escXml(author)}"` : ''} modificationDateTime="${escXml(creationDateTime)}">`,
    '    <coordinateInfo>',
    '      <fbd><scaling x="1" y="1" /></fbd>',
    '      <ld><scaling x="1" y="1" /></ld>',
    '      <sfc><scaling x="1" y="1" /></sfc>',
    '    </coordinateInfo>',
    '  </contentHeader>',
    '  <types>',
    '    <dataTypes>',
    ...dataTypes.map(renderDataType),
    '    </dataTypes>',
    '    <pous>',
    ...pous.map(renderPou),
    '    </pous>',
    '  </types>',
    '  <instances>',
    '    <configurations>',
    '      <configuration name="Config">',
    '        <resource name="Res">',
  ];
  for (const gvl of globalVars) {
    lines.push(`          <globalVars name="${escXml(gvl.name)}">`);
    for (const v of gvl.vars || []) {
      lines.push(`            <variable name="${escXml(v.name)}">`);
      lines.push('              <type>');
      lines.push(renderTypeRef(v.type, '                '));
      lines.push('              </type>');
      if (v.initialValue !== undefined && v.initialValue !== '') {
        lines.push(`              <initialValue><simpleValue value="${escXml(v.initialValue)}" /></initialValue>`);
      }
      lines.push('            </variable>');
    }
    lines.push('          </globalVars>');
  }
  lines.push(
    '        </resource>',
    '      </configuration>',
    '    </configurations>',
    '  </instances>',
    '</project>',
  );
  return lines.join('\n') + '\n';
}

function attrVal(attrs, name) {
  const m = new RegExp(`\\b${name}\\s*=\\s*"([^"]*)"`, 'i').exec(attrs || '');
  return m ? m[1] : '';
}

export function inspectPlcOpenXml(xmlString) {
  const xml = String(xmlString || '');
  const projectMatch = /<project\b([^>]*)>/i.exec(xml);
  const fhMatch = /<fileHeader\b([^>]*)\/?>/i.exec(xml);
  const chMatch = /<contentHeader\b([^>]*)>/i.exec(xml);

  const dataTypes = [];
  for (const m of xml.matchAll(/<dataType\b([^>]*)>/gi)) {
    const name = attrVal(m[1], 'name');
    if (name) dataTypes.push(name);
  }

  const pous = [];
  for (const m of xml.matchAll(/<pou\b([^>]*)>([\s\S]*?)<\/pou>/gi)) {
    const name = attrVal(m[1], 'name');
    const pouType = attrVal(m[1], 'pouType');
    const body = m[2];
    const languages = [];
    for (const lang of ['ST', 'LD', 'FBD', 'SFC', 'IL', 'CFC']) {
      if (new RegExp(`<${lang}\\b`, 'i').test(body)) languages.push(lang);
    }
    pous.push({ name, pouType, languages });
  }

  const globalVars = [];
  for (const m of xml.matchAll(/<globalVars\b([^>]*)>/gi)) {
    globalVars.push(attrVal(m[1], 'name') || '(unnamed)');
  }

  const tasks = [];
  for (const m of xml.matchAll(/<task\b([^>]*)>/gi)) {
    const name = attrVal(m[1], 'name');
    if (name) tasks.push({ name, interval: attrVal(m[1], 'interval'), priority: attrVal(m[1], 'priority') });
  }

  const xmlns = projectMatch ? attrVal(projectMatch[1], 'xmlns') : '';
  return {
    isPlcOpenXml: Boolean(projectMatch),
    xmlns,
    isTc60201: xmlns.includes('tc6_0201'),
    fileHeader: fhMatch ? {
      companyName: attrVal(fhMatch[1], 'companyName'),
      productName: attrVal(fhMatch[1], 'productName'),
      productVersion: attrVal(fhMatch[1], 'productVersion'),
    } : null,
    projectName: chMatch ? attrVal(chMatch[1], 'name') : '',
    dataTypes,
    pous,
    globalVars,
    tasks,
    bytes: Buffer.byteLength(xml, 'utf8'),
  };
}

export function diffPlcOpenXml(xmlBefore, xmlAfter) {
  const a = inspectPlcOpenXml(xmlBefore);
  const b = inspectPlcOpenXml(xmlAfter);
  const diffSet = (arrA, arrB) => ({
    added: arrB.filter((x) => !arrA.includes(x)),
    removed: arrA.filter((x) => !arrB.includes(x)),
  });
  return {
    dataTypes: diffSet(a.dataTypes, b.dataTypes),
    pous: diffSet(a.pous.map((p) => p.name), b.pous.map((p) => p.name)),
    globalVars: diffSet(a.globalVars, b.globalVars),
    tasks: diffSet(a.tasks.map((t) => t.name), b.tasks.map((t) => t.name)),
  };
}
