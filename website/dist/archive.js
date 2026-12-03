(() => {
  "use strict";

  const art = document.querySelector("[data-archive-art]");
  const canvas = art?.querySelector("canvas");
  const context = canvas?.getContext("2d");
  if (!context) return;

  const symbols = "·.:+*=0137#@";
  const mono = '"SFMono-Regular", Menlo, Consolas, monospace';
  const period = 10900;
  // The settled view is also used by the poster and reduced-motion mode.
  const stillTime = 5580;
  const verticalCenter = 0.535;
  const sheet = { width: 594, depth: 344, columns: 13, rows: 8, inset: 13, layers: 8 };
  const tile = { width: 86, height: 57, kinds: 6, variations: 6 };
  const cellWidth = (sheet.width - 2 * sheet.inset) / sheet.columns;
  const cellDepth = (sheet.depth - 2 * sheet.inset) / sheet.rows;
  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");

  function seededRandom(seed) {
    return () => {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      return seed / 4294967296;
    };
  }

  function surface(width, height) {
    const image = document.createElement("canvas");
    image.width = width;
    image.height = height;
    return image;
  }

  // Each tile is a small example of something a screen capture might contain.
  function makeThumbnails(photo) {
    const atlas = surface(tile.width * tile.kinds, tile.height * tile.variations);
    const paint = atlas.getContext("2d");
    const colors = ["#a4c17d", "#b5cabe", "#9aaa70", "#bfa781", "#789c8b", "#c4d6a9"];
    const random = seededRandom(601);

    for (let row = 0; row < tile.variations; row += 1) {
      for (let kind = 0; kind < tile.kinds; kind += 1) {
        const ink = colors[row];
        paint.save();
        paint.translate(kind * tile.width, row * tile.height);
        paint.fillStyle = kind === 2 ? "#cfceb7" : "#18261e";
        paint.fillRect(0, 0, tile.width, tile.height);
        paint.fillStyle = kind === 2 ? "#b3b4a1" : "#344436";
        paint.fillRect(0, 0, tile.width, 9);
        paint.fillStyle = ink;
        for (let dot = 0; dot < 3; dot += 1) paint.fillRect(5 + dot * 5, 3, 2, 2);

        if (kind === 0 && photo) {
          const crop = 0.60 + 0.06 * row;
          const width = photo.width * crop;
          const height = photo.height * crop;
          paint.drawImage(photo, (photo.width - width) / 2, 0.48 * (photo.height - height), width, height, 0, 9, 86, 48);
        } else if (kind === 1 || kind === 0) {
          paint.fillStyle = "#5a6956";
          paint.fillRect(8, 45, 70, 1);
          paint.fillStyle = ink;
          for (let bar = 0; bar < 9; bar += 1) {
            const height = 8 + Math.floor(random() * 25);
            paint.fillRect(10 + bar * 7.5, 45 - height, 4, height);
          }
        } else if (kind === 2) {
          paint.fillStyle = "#535d4b";
          paint.fillRect(7, 15, 48, 4);
          for (let line = 0; line < 5; line += 1) {
            paint.fillRect(7, 24 + line * 5, 31 + Math.floor(random() * 40), 1.5);
          }
        } else if (kind === 3) {
          paint.fillStyle = "#4b6351";
          paint.fillRect(32, 14, 47, 11);
          paint.fillStyle = ink;
          paint.fillRect(38, 18, 34, 2);
          paint.fillRect(8, 33, 46, 2);
          paint.fillRect(8, 38, 60, 2);
          paint.fillRect(8, 43, 32, 2);
        } else if (kind === 4) {
          paint.fillStyle = "#2d3f32";
          paint.fillRect(11, 16, 64, 33);
          paint.strokeStyle = ink;
          paint.lineWidth = 2;
          paint.beginPath();
          paint.ellipse(46, 33, 21, 10, -0.14, 0.16, Math.PI * 2 - 0.12);
          paint.stroke();
          paint.fillStyle = ink;
          paint.font = `8px ${mono}`;
          paint.fillText(`#${row + 1}`, 19, 24);
        } else {
          paint.fillStyle = ink;
          paint.font = `8px ${mono}`;
          paint.fillText("01  /  +  [ ]", 6, 24);
          paint.fillText("· : : ## = .", 6, 35);
          paint.fillText("[ ] @ .  17", 6, 46);
        }
        paint.restore();
      }
    }
    return atlas;
  }

  function copyTile(target, atlas, kind, row, x, y, width, height) {
    target.drawImage(atlas, kind * tile.width, row * tile.height, tile.width, tile.height, x, y, width, height);
  }

  function makeSheets(atlas) {
    const random = seededRandom(3571);
    return Array.from({ length: sheet.layers }, (_, layer) => {
      const images = surface(sheet.width, sheet.depth);
      const letters = surface(sheet.width, sheet.depth);
      const imagesPaint = images.getContext("2d");
      const lettersPaint = letters.getContext("2d");
      lettersPaint.font = `11px ${mono}`;

      for (let row = 0; row < sheet.rows; row += 1) {
        for (let column = 0; column < sheet.columns; column += 1) {
          const x = sheet.inset + column * cellWidth;
          const y = sheet.inset + row * cellDepth;
          const kind = Math.floor(random() * tile.kinds);
          const variation = (column + row * 3 + layer) % tile.variations;
          const value = symbols[Math.floor(random() * symbols.length)];
          const number = symbols[Math.floor(random() * symbols.length)];

          lettersPaint.strokeStyle = "#71825730";
          lettersPaint.strokeRect(x + 0.5, y + 0.5, cellWidth - 5, cellDepth - 5);
          lettersPaint.fillStyle = `rgba(195, 222, 159, ${0.27 + 0.61 * random()})`;
          lettersPaint.fillText(`${value} ${number}`, x + 7, y + cellDepth * 0.59);
          if (random() > 0.10) {
            copyTile(imagesPaint, atlas, kind, variation, x + 1, y + 1, cellWidth - 5, cellDepth - 5);
          }
        }
      }
      return { images, letters };
    });
  }

  function makeField() {
    const field = surface(923, 530);
    const paint = field.getContext("2d");
    const random = seededRandom(342);
    paint.font = `11px ${mono}`;

    for (let y = 12; y < field.height; y += 13) {
      for (let x = 12; x < field.width; x += 13) {
        const distance = Math.hypot((x - field.width / 2) / 460, (y - field.height / 2) / 265);
        if (distance > 0.97 || random() > 0.42) continue;
        paint.fillStyle = `rgba(172, 201, 139, ${(1 - distance * 0.78) * (0.09 + 0.23 * random())})`;
        paint.fillText(random() < 0.66 ? "·" : symbols[Math.floor(random() * symbols.length)], x, y);
      }
    }
    return field;
  }

  const random = seededRandom(93);
  const fragments = Array.from({ length: 55 }, (_, index) => ({
    angle: index * 2.399963 + 0.5 * random(),
    column: 0.5 + random() * (sheet.columns - 1),
    row: 0.5 + random() * (sheet.rows - 1),
    drift: 120 + 190 * random(),
    lift: 38 + 72 * random(),
    kind: index % tile.kinds,
    color: index % tile.variations,
    symbol: symbols[Math.floor(random() * symbols.length)],
  }));

  function smooth(start, end, value) {
    const fraction = Math.max(0, Math.min(1, (value - start) / (end - start)));
    return fraction * fraction * (3 - 2 * fraction);
  }

  function placement(index, open) {
    const level = index - (sheet.layers - 1) / 2;
    return {
      x: -sheet.width / 2 + level * open * 7,
      y: level * (14 + open * 7),
      z: -sheet.depth / 2 - level * open * 5,
    };
  }

  function drawSheet(layer, offset, amount, camera, brightness) {
    const [left, top] = camera.project(offset.x, offset.y, offset.z);
    const [frontX, frontY] = camera.project(offset.x, offset.y, offset.z + sheet.depth);
    const [rightX, rightY] = camera.project(offset.x + sheet.width, offset.y, offset.z);
    const thickness = 4.5;

    context.save();
    context.globalAlpha = brightness;
    context.transform(camera.xx, camera.xy, 0, 1, frontX, frontY);
    context.fillStyle = "#2a3927";
    context.fillRect(0, 0, sheet.width, thickness);
    context.fillStyle = "#637552";
    context.fillRect(0, thickness, sheet.width, 0.7);
    context.restore();

    context.save();
    context.globalAlpha = brightness;
    context.transform(camera.zx, camera.zy, 0, 1, rightX, rightY);
    context.fillStyle = "#18251c";
    context.fillRect(0, 0, sheet.depth, thickness);
    context.restore();

    context.save();
    context.globalAlpha = brightness;
    context.transform(camera.xx, camera.xy, camera.zx, camera.zy, left, top);
    context.fillStyle = "#111914";
    context.fillRect(0, 0, sheet.width, sheet.depth);
    context.drawImage(layer.letters, 0, 0);
    if (amount > 0) {
      const edge = sheet.inset + amount * (sheet.width - 2 * sheet.inset);
      context.save();
      context.beginPath();
      context.rect(0, 0, edge, sheet.depth);
      context.clip();
      context.drawImage(layer.images, 0, 0);
      context.restore();
      if (amount < 0.995) {
        const beam = context.createLinearGradient(edge - 38, 0, edge + 2, 0);
        beam.addColorStop(0, "#d2f68300");
        beam.addColorStop(1, "#d2f68366");
        context.fillStyle = beam;
        context.fillRect(edge - 38, sheet.inset - 2, 40, sheet.depth - 2 * sheet.inset + 4);
        context.fillStyle = "#dcf4a2c4";
        context.fillRect(edge - 1, 5, 1.4, sheet.depth - 10);
      }
    }
    context.strokeStyle = "#788e5c";
    context.lineWidth = 1.25;
    context.strokeRect(0.5, 0.5, sheet.width - 1, sheet.depth - 1);
    context.strokeStyle = "#d5ed9e";
    context.lineWidth = 2;
    context.beginPath();
    context.moveTo(2, 20);
    context.lineTo(2, 2);
    context.lineTo(20, 2);
    context.moveTo(sheet.width - 20, sheet.depth - 2);
    context.lineTo(sheet.width - 2, sheet.depth - 2);
    context.lineTo(sheet.width - 2, sheet.depth - 20);
    context.stroke();
    context.restore();
  }

  function drawFragments(atlas, camera, offset, open, time, scale) {
    const visibility = smooth(0.06, 0.76, open);
    if (!visibility) return;
    const halfWidth = width / (2 * scale);
    const top = height * verticalCenter / scale;
    const bottom = height * (1 - verticalCenter) / scale;
    context.save();
    context.font = `14px ${mono}`;
    context.textAlign = "center";

    for (let index = 0; index < fragments.length; index += 1) {
      const fragment = fragments[index];
      const angle = fragment.angle + 0.36 * Math.sin(time + index * 0.2);
      const travel = open * (0.6 + 0.4 * Math.sin(fragment.angle) ** 2);
      const x = offset.x + sheet.inset + fragment.column * cellWidth + Math.cos(angle) * fragment.drift * travel;
      const z = offset.z + sheet.inset + fragment.row * cellDepth + Math.sin(angle) * fragment.drift * travel;
      const y = offset.y + 12 + fragment.lift * travel;
      const [screenX, screenY] = camera.project(x, y, z);
      const edge = Math.min(halfWidth - Math.abs(screenX), top + screenY, bottom - screenY);
      const opacity = visibility * smooth(10, 42, edge);
      if (!opacity) continue;
      context.globalAlpha = opacity * (0.52 + 0.34 * Math.sin(angle) ** 2);
      if (index % 4 === 0) {
        context.save();
        context.translate(screenX, screenY);
        context.rotate(Math.sin(angle) * 0.24);
        copyTile(context, atlas, fragment.kind, fragment.color, -14, -9, 28, 18);
        context.strokeStyle = "#bbd58a";
        context.lineWidth = 0.7;
        context.strokeRect(-14, -9, 28, 18);
        context.restore();
      } else {
        context.fillStyle = index % 5 === 0 ? "#dbf3a8" : "#9bb17e";
        context.fillText(fragment.symbol, screenX, screenY);
      }
    }
    context.restore();
  }

  let atlas;
  let sheets;
  let field;
  let width = 0;
  let height = 0;
  let density = 1;

  function paint(time) {
    if (!sheets || !width || !height) return;
    const phase = (time % period) / period;
    const orbit = phase * Math.PI * 2;
    const yaw = 0.61 + 0.06 * Math.sin(orbit);
    const pitch = 0.53 + 0.025 * Math.cos(orbit);
    const xx = Math.cos(yaw);
    const xy = Math.sin(yaw) * Math.sin(pitch);
    const zx = -Math.sin(yaw);
    const zy = Math.cos(yaw) * Math.sin(pitch);
    const vertical = Math.cos(pitch);
    const camera = {
      xx, xy, zx, zy,
      project: (x, y, z) => [xx * x + zx * z, xy * x + zy * z - vertical * y],
    };
    const scale = Math.min(width / (width < 480 ? 768 : 825), height / 458);

    context.setTransform(density, 0, 0, density, 0, 0);
    context.clearRect(0, 0, width, height);
    context.save();
    context.translate(width / 2, height * verticalCenter);
    context.scale(scale, scale);
    context.drawImage(field, -field.width / 2, -field.height / 2);

    let top;
    let open;
    for (let index = 0; index < sheets.length; index += 1) {
      const arrival = smooth(0.035 + index * 0.024, 0.28 + index * 0.026, phase);
      const release = smooth(0.77 + index * 0.01, 1, phase);
      const amount = arrival * (1 - release);
      open = 1 - amount;
      top = placement(index, open);
      drawSheet(sheets[index], top, amount, camera, 0.67 + 0.33 * index / (sheets.length - 1));
    }
    drawFragments(atlas, camera, top, open, orbit, scale);
    context.restore();
  }

  let elapsed = 2460;
  let previousFrame = null;
  let frame = null;
  let inView = false;

  function tick(now) {
    frame = null;
    if (previousFrame === null || now - previousFrame >= 32) {
      if (previousFrame !== null) elapsed += Math.min(64, now - previousFrame);
      previousFrame = now;
      paint(elapsed);
    }
    frame = window.requestAnimationFrame(tick);
  }

  function updatePlayback() {
    const playing = sheets && inView && !document.hidden && !motion.matches;
    if (playing) {
      if (frame === null) frame = window.requestAnimationFrame(tick);
      return;
    }
    if (frame !== null) window.cancelAnimationFrame(frame);
    frame = null;
    previousFrame = null;
    if (motion.matches) paint(stillTime);
  }

  function resize() {
    width = art.clientWidth;
    height = art.clientHeight;
    density = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(width * density);
    canvas.height = Math.round(height * density);
    paint(motion.matches ? stillTime : elapsed);
    if (sheets && width && height) art.setAttribute("data-rendered", "");
  }

  function load(photo) {
    atlas = makeThumbnails(photo);
    sheets = makeSheets(atlas);
    field = makeField();
    resize();
    updatePlayback();
  }

  if ("IntersectionObserver" in window) {
    new IntersectionObserver(([entry]) => {
      inView = entry.isIntersecting;
      updatePlayback();
    }).observe(art);
  } else {
    inView = true;
  }
  if ("ResizeObserver" in window) new ResizeObserver(resize).observe(art);
  else window.addEventListener("resize", resize);
  document.addEventListener("visibilitychange", updatePlayback);
  motion.addEventListener("change", updatePlayback);

  const photo = new Image();
  photo.onload = () => load(photo);
  photo.onerror = () => load(null);
  photo.src = art.dataset.photo;
})();
