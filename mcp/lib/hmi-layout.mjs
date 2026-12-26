// Declarative HMI screen layout planner and executor targeting iFA V1.5.3.5+
// native screen element CRUD RPCs (CreateScreenElement, UpdateScreenElementProperty,
// GetScreenElements, GetScreenElementProperty).

export const ELEMENT_ALIASES = {
  button: { elementName: '按钮', width: 120, height: 40 },
  bitbutton: { elementName: '位按钮', width: 120, height: 40 },
  wordbutton: { elementName: '字按钮', width: 120, height: 40 },
  label: { elementName: '文本域', width: 160, height: 32 },
  text: { elementName: '文本域', width: 160, height: 32 },
  rect: { elementName: '矩形', width: 160, height: 80 },
  circle: { elementName: '圆形', width: 64, height: 64 },
  indicator: { elementName: '位指示灯', width: 48, height: 48 },
  wordindicator: { elementName: '字指示灯', width: 64, height: 48 },
  iofield: { elementName: '数值IO域', width: 140, height: 36 },
  numberio: { elementName: '数值IO域', width: 140, height: 36 },
  stringio: { elementName: '文本IO域', width: 180, height: 36 },
  progressbar: { elementName: '进度条', width: 220, height: 28 },
  slider: { elementName: '滑动条', width: 220, height: 36 },
  gauge: { elementName: '仪表', width: 180, height: 180 },
  alarmview: { elementName: '报警视图', width: 640, height: 240 },
  trendview: { elementName: '趋势视图', width: 640, height: 260 },
};

function boxesOverlap(a, b) {
  return (
    a.x < b.x + b.width &&
    a.x + a.width > b.x &&
    a.y < b.y + b.height &&
    a.y + a.height > b.y
  );
}

export function planHmiLayout(layout = {}) {
  const canvasW = Number(layout?.canvas?.width ?? 1024);
  const canvasH = Number(layout?.canvas?.height ?? 600);
  const rawWidgets = Array.isArray(layout?.widgets) ? layout.widgets : [];
  if (!Number.isFinite(canvasW) || canvasW <= 0 || !Number.isFinite(canvasH) || canvasH <= 0) {
    throw new Error('layout.canvas width/height must be positive numbers.');
  }
  if (rawWidgets.length === 0) {
    throw new Error('layout.widgets must be a non-empty array.');
  }

  const grid = layout?.grid || null;
  const cols = grid ? Math.max(1, Number(grid.cols || 2)) : 0;
  const gapX = grid ? Math.max(0, Number(grid.gapX ?? 16)) : 0;
  const gapY = grid ? Math.max(0, Number(grid.gapY ?? 16)) : 0;
  const gridX = grid ? Number(grid.x ?? 24) : 0;
  const gridY = grid ? Number(grid.y ?? 24) : 0;
  const gridW = grid ? Number(grid.width ?? (canvasW - gridX * 2)) : 0;
  const cellW = grid ? Math.floor((gridW - gapX * (cols - 1)) / cols) : 0;

  let gridIndex = 0;
  const rowHeights = new Map();
  const placed = [];
  const errors = [];
  const warnings = [];

  for (let i = 0; i < rawWidgets.length; i++) {
    const w = rawWidgets[i];
    if (!w || typeof w !== 'object') {
      errors.push(`widgets[${i}] must be an object`);
      continue;
    }
    const kindKey = String(w.kind || '').trim().toLowerCase();
    const alias = ELEMENT_ALIASES[kindKey];
    const elementName = w.elementName || alias?.elementName;
    if (!elementName) {
      errors.push(`widgets[${i}] needs elementName or known kind (${Object.keys(ELEMENT_ALIASES).join(', ')})`);
      continue;
    }

    const width = Number(w.width ?? (grid && w.x === undefined ? cellW : alias?.width ?? 120));
    const height = Number(w.height ?? alias?.height ?? 40);
    if (!Number.isFinite(width) || width <= 0 || !Number.isFinite(height) || height <= 0) {
      errors.push(`widgets[${i}] (${w.name || elementName}) has invalid size ${width}x${height}`);
      continue;
    }

    let x = w.x !== undefined ? Number(w.x) : null;
    let y = w.y !== undefined ? Number(w.y) : null;
    if (x === null || y === null) {
      if (!grid) {
        errors.push(`widgets[${i}] (${w.name || elementName}) omits x/y without a layout.grid specification`);
        continue;
      }
      const col = gridIndex % cols;
      const row = Math.floor(gridIndex / cols);
      let curY = gridY;
      for (let r = 0; r < row; r++) curY += (rowHeights.get(r) || height) + gapY;
      x = x === null ? gridX + col * (cellW + gapX) : x;
      y = y === null ? curY : y;
      rowHeights.set(row, Math.max(rowHeights.get(row) || 0, height));
      gridIndex++;
    }

    const props = { ...(w.properties && typeof w.properties === 'object' ? w.properties : {}) };
    if (props.Size === undefined) props.Size = `${Math.round(width)},${Math.round(height)}`;
    if (w.text !== undefined && props.TextContent === undefined) props.TextContent = String(w.text);
    if (w.name && props.Name === undefined) props.Name = String(w.name);

    const item = {
      index: i,
      name: w.name || `${elementName}_${i + 1}`,
      elementName,
      x: Math.round(x),
      y: Math.round(y),
      width: Math.round(width),
      height: Math.round(height),
      properties: props,
    };

    if (item.x < 0 || item.y < 0 || item.x + item.width > canvasW || item.y + item.height > canvasH) {
      errors.push(`Widget '${item.name}' (${item.x},${item.y} ${item.width}x${item.height}) exceeds canvas ${canvasW}x${canvasH}`);
    }
    placed.push(item);
  }

  for (let i = 0; i < placed.length; i++) {
    for (let j = i + 1; j < placed.length; j++) {
      if (boxesOverlap(placed[i], placed[j])) {
        const msg = `Overlap between '${placed[i].name}' and '${placed[j].name}'`;
        if (layout?.allowOverlap) warnings.push(msg);
        else errors.push(msg);
      }
    }
  }

  return {
    ok: errors.length === 0,
    canvas: { width: canvasW, height: canvasH },
    count: placed.length,
    errors,
    warnings,
    widgets: placed,
  };
}

export async function applyHmiLayout(client, { hmiName, screenName, layout, dryRun = false, verify = true }) {
  const plan = planHmiLayout(layout);
  if (!plan.ok || dryRun) {
    return { dryRun: Boolean(dryRun), applied: 0, plan };
  }

  const created = [];
  for (const w of plan.widgets) {
    const before = await client.call('OpenApiView.v1.IViewDeviceProtoService/GetScreenElements', {
      deviceName: hmiName,
      screenName,
      elementType: '',
    });
    const beforeIds = new Set(
      (Array.isArray(before?.data) ? before.data : []).map((e) => Number(e.elmId ?? e.ElmId ?? e.id))
    );

    const cr = await client.call('OpenApiView.v1.IViewDeviceProtoService/CreateScreenElement', {
      deviceName: hmiName,
      screenName,
      elementName: w.elementName,
      xPosition: w.x,
      yPosition: w.y,
    });
    if (cr.code !== 0) {
      return {
        ok: false,
        stage: 'create',
        failedWidget: w.name,
        error: `code=${cr.code} ${cr.message || ''}`,
        applied: created.length,
        created,
        plan,
      };
    }

    // Resolve the newly created ElmId either from response or diffing GetScreenElements
    let elmId = Number(cr.data);
    if (!Number.isInteger(elmId) || elmId <= 0) {
      const after = await client.call('OpenApiView.v1.IViewDeviceProtoService/GetScreenElements', {
        deviceName: hmiName,
        screenName,
        elementType: '',
      });
      const added = (Array.isArray(after?.data) ? after.data : [])
        .map((e) => Number(e.elmId ?? e.ElmId ?? e.id))
        .filter((id) => Number.isInteger(id) && id > 0 && !beforeIds.has(id));
      if (added.length > 0) elmId = added[added.length - 1];
    }

    let propUpdated = false;
    if (Number.isInteger(elmId) && elmId > 0 && Object.keys(w.properties).length > 0) {
      const up = await client.call('OpenApiView.v1.IViewDeviceProtoService/UpdateScreenElementProperty', {
        deviceName: hmiName,
        screenName,
        elementIds: [elmId],
        data: JSON.stringify(w.properties),
      });
      if (up.code !== 0) {
        return {
          ok: false,
          stage: 'update-property',
          failedWidget: w.name,
          elementId: elmId,
          error: `code=${up.code} ${up.message || ''}`,
          applied: created.length,
          created,
          plan,
        };
      }
      propUpdated = true;
    }

    created.push({ name: w.name, elementName: w.elementName, elementId: elmId || null, propUpdated });
  }

  let verified = null;
  if (verify) {
    const ids = created.map((c) => c.elementId).filter((id) => Number.isInteger(id) && id > 0);
    if (ids.length > 0) {
      const rb = await client.call('OpenApiView.v1.IViewDeviceProtoService/GetScreenElementProperty', {
        deviceName: hmiName,
        screenName,
        elementIds: ids,
      });
      verified = {
        code: rb?.code,
        readCount: Array.isArray(rb?.propertyList) ? rb.propertyList.length : 0,
        expectedCount: ids.length,
      };
    }
  }

  return { ok: true, dryRun: false, applied: created.length, created, verified, plan };
}
