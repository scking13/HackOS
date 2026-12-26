/**
 * HackOS Google Calendar 2-Way Bridge (Google Apps Script)
 * ========================================================
 * Deploy as a Web App:
 *   - Execute as: Me (your Gmail account)
 *   - Who has access: Anyone (protected by SECRET_TOKEN below)
 *
 * Copy the resulting Web App URL (https://script.google.com/macros/s/.../exec)
 * and your SECRET_TOKEN into HackOS Calendar -> [Gmail] -> Bridge 2-Way
 * (or run scripts\setup_gcal.ps1 on Windows to auto-configure gcal_local.cfg).
 */

const SECRET_TOKEN = "CHANGE_ME_TO_A_RANDOM_SECRET";

function jsonOut(obj) {
  return ContentService
    .createTextOutput(JSON.stringify(obj))
    .setMimeType(ContentService.MimeType.JSON);
}

function cleanAscii(str, maxLen) {
  if (!str) return "";
  return String(str).replace(/[^\x20-\x7E]/g, " ").trim().slice(0, maxLen);
}

function pad2(n) {
  return n < 10 ? "0" + n : "" + n;
}

function fmtDate(d, tz) {
  return Utilities.formatDate(d, tz, "yyyy-MM-dd");
}

function fmtTime(d, tz) {
  return Utilities.formatDate(d, tz, "HH:mm");
}

function getTzOffsetHours(tz) {
  var off = Utilities.formatDate(new Date(), tz, "Z"); // e.g. "-0500"
  var sign = off.charAt(0) === "-" ? -1 : 1;
  return sign * parseInt(off.slice(1, 3), 10);
}

function checkToken(e) {
  var tok = (e && e.parameter && e.parameter.token) ? e.parameter.token : "";
  return SECRET_TOKEN && tok === SECRET_TOKEN;
}

function doGet(e) {
  if (!checkToken(e)) {
    return jsonOut({ ok: false, error: "unauthorized" });
  }
  var cal = CalendarApp.getDefaultCalendar();
  var tz = cal.getTimeZone();
  var startStr = (e.parameter.start || "");
  var endStr = (e.parameter.end || "");
  var now = new Date();
  var start = startStr ? new Date(startStr + "T00:00:00") : new Date(now.getFullYear(), now.getMonth(), 1);
  var end = endStr ? new Date(endStr + "T23:59:59") : new Date(now.getFullYear(), now.getMonth() + 1, 0, 23, 59, 59);

  var events = cal.getEvents(start, end);
  var items = events.slice(0, 100).map(function(ev) {
    var allDay = ev.isAllDayEvent();
    var c = parseInt(ev.getColor() || "1", 10);
    if (isNaN(c) || c < 0) c = 0;
    return {
      id: ev.getId(),
      s: fmtDate(ev.getStartTime(), tz),
      t: allDay ? "00:00" : fmtTime(ev.getStartTime(), tz),
      e: allDay ? "23:59" : fmtTime(ev.getEndTime(), tz),
      a: allDay ? 1 : 0,
      c: c % 6,
      n: cleanAscii(ev.getTitle(), 60),
      l: cleanAscii(ev.getLocation(), 44)
    };
  });

  return jsonOut({ ok: true, tz: getTzOffsetHours(tz), items: items });
}

function doPost(e) {
  if (!checkToken(e)) {
    return jsonOut({ ok: false, error: "unauthorized" });
  }
  var action = (e.parameter.action || "").toLowerCase();
  var body = {};
  try {
    body = JSON.parse(e.postData.contents || "{}");
  } catch (err) {
    return jsonOut({ ok: false, error: "invalid_json" });
  }

  var cal = CalendarApp.getDefaultCalendar();
  if (action === "create") {
    var ev;
    var title = cleanAscii(body.n || "New Event", 60);
    var opts = { location: cleanAscii(body.l || "", 44) };
    if (body.a) {
      ev = cal.createAllDayEvent(title, new Date(body.s + "T12:00:00"), opts);
    } else {
      var st = new Date(body.s + "T" + (body.t || "09:00") + ":00");
      var en = new Date(body.s + "T" + (body.e || "10:00") + ":00");
      ev = cal.createEvent(title, st, en, opts);
    }
    if (body.c !== undefined) ev.setColor(String((body.c % 6) + 1));
    return jsonOut({ ok: true, id: ev.getId() });
  }

  if (action === "update" && body.id) {
    var evU = cal.getEventById(body.id);
    if (!evU) return jsonOut({ ok: false, error: "not_found" });
    evU.setTitle(cleanAscii(body.n || evU.getTitle(), 60));
    evU.setLocation(cleanAscii(body.l || "", 44));
    if (body.a) {
      evU.setAllDayDate(new Date(body.s + "T12:00:00"));
    } else {
      evU.setTime(
        new Date(body.s + "T" + (body.t || "09:00") + ":00"),
        new Date(body.s + "T" + (body.e || "10:00") + ":00")
      );
    }
    if (body.c !== undefined) evU.setColor(String((body.c % 6) + 1));
    return jsonOut({ ok: true, id: evU.getId() });
  }

  if (action === "delete" && body.id) {
    var evD = cal.getEventById(body.id);
    if (evD) evD.deleteEvent();
    return jsonOut({ ok: true });
  }

  return jsonOut({ ok: false, error: "unknown_action" });
}
