// =====================================================================
// PROJECT 3 : Smart Office Seat & Co-working Space Allocation System
// CO4 extension – MongoDB documents for FLEXIBLE workspace configuration
// (floor-plan coordinates, IoT sensors, equipment, layout options) and
// sensor occupancy events.
//
// Run:   mongosh "mongodb://localhost:27017" nosql/mongo_workspace_config.js
// Atlas: mongosh "mongodb+srv://<cluster>.mongodb.net/" --username <user> nosql/mongo_workspace_config.js
//
// Why a document store?
//  * A boardroom has VC codecs, a layout list and catering options; a desk
//    has a monitor model and a sit-stand range; a phone booth has none of
//    these. A relational model needs many nullable columns or an EAV table.
//  * IoT occupancy sensors stream small events at high volume; they are
//    append-only and analysed in aggregate – a good fit for a collection.
//  * Bookings stay in PostgreSQL: the overlap rule is an exclusion
//    constraint and allocation needs ACID transactions.
// Link key: ws_code (UNIQUE in PostgreSQL).
// =====================================================================

db = db.getSiblingDB("smart_office");
db.workspace_config.drop();
db.occupancy_events.drop();

db.createCollection("workspace_config", {
  validator: { $jsonSchema: { bsonType: "object", required: ["ws_code", "kind"],
    properties: { ws_code: { bsonType: "string" }, kind: { enum: ["DESK", "ROOM"] } } } } });

// ------------------------------------------------------------------ CREATE
db.workspace_config.insertMany([
  { ws_code: "DESK-102", kind: "DESK", floor_plan: { x: 12.5, y: 4.0, floor: 1, office: "BLR-HQ" },
    equipment: { monitors: [ { model: "Dell U2723QE", size_in: 27 } ], dock: "Dell WD22TB4", chair: "Herman Miller Aeron" },
    sensor: { id: "OCC-1021", type: "PIR", battery_pct: 81 }, preferences_supported: ["sit-stand", "window"] },
  { ws_code: "DESK-118", kind: "DESK", floor_plan: { x: 3.0, y: 9.5, floor: 1, office: "BLR-HQ" },
    equipment: { monitors: [ { model: "LG 27UP850", size_in: 27 }, { model: "LG 27UP850", size_in: 27 } ], sit_stand_cm: [65, 125] },
    sensor: { id: "OCC-1180", type: "THERMAL", battery_pct: 34 } },
  { ws_code: "RM-ATLAS", kind: "ROOM", floor_plan: { x: 40, y: 22, floor: 3, office: "BLR-HQ" },
    av: { codec: "Cisco Room Kit Pro", displays: 2, cameras: ["front", "presenter"], mic_zones: 4 },
    layouts: [ { name: "boardroom", seats: 24 }, { name: "u-shape", seats: 18 } ],
    catering: true, sensor: { id: "OCC-3001", type: "PEOPLE_COUNTER", battery_pct: 100 } },
  { ws_code: "RM-ACAD", kind: "ROOM", floor_plan: { x: 10, y: 30, floor: 3, office: "BLR-HQ" },
    av: { codec: "Poly Studio X70", displays: 3 }, layouts: [ { name: "classroom", seats: 40 }, { name: "theatre", seats: 55 } ],
    sensor: { id: "OCC-3008", type: "PEOPLE_COUNTER", battery_pct: 18 } },
  { ws_code: "RM-POD1", kind: "ROOM", floor_plan: { x: 2, y: 2, floor: 3, office: "BLR-HQ" }, acoustic_rating: "STC-35" }
]);

// sensor events (would normally arrive from an MQTT/IoT pipeline)
const now = new Date();
const ev = [];
for (let i = 0; i < 60; i++) {
  ev.push({ ws_code: ["DESK-102", "DESK-118", "RM-ATLAS", "RM-ACAD"][i % 4],
            ts: new Date(now.getTime() - i * 15 * 60000),
            occupied: (i % 3) !== 0,
            people: (i % 4 >= 2) ? (i % 7) + 1 : ((i % 3) !== 0 ? 1 : 0) });
}
db.occupancy_events.insertMany(ev);

// ------------------------------------------------------------------ READ
print("--- Rooms that can be laid out for at least 30 seats (query inside an array)");
db.workspace_config.find({ layouts: { $elemMatch: { seats: { $gte: 30 } } } }, { _id: 0, ws_code: 1, layouts: 1 }).forEach(printjson);
print("--- Desks with two or more monitors ($size on array is exact, so use $exists on index 1)");
db.workspace_config.find({ kind: "DESK", "equipment.monitors.1": { $exists: true } }, { _id: 0, ws_code: 1 }).forEach(printjson);

// ------------------------------------------------------------------ UPDATE / DELETE
db.workspace_config.updateOne({ ws_code: "RM-ACAD" }, { $set: { "sensor.battery_pct": 100, "sensor.replaced_on": new Date() } });
db.workspace_config.updateMany({ kind: "DESK" }, { $addToSet: { preferences_supported: "dock" } });
db.occupancy_events.deleteMany({ ts: { $lt: new Date(now.getTime() - 30 * 24 * 3600 * 1000) } });   // retention: 30 days

// ------------------------------------------------------------------ INDEXES
db.workspace_config.createIndex({ ws_code: 1 }, { unique: true });
db.workspace_config.createIndex({ "floor_plan.office": 1, "floor_plan.floor": 1 });
db.occupancy_events.createIndex({ ws_code: 1, ts: -1 });

// ------------------------------------------------------------------ AGGREGATIONS
print("--- Sensors that need a battery change (< 40 %)");
db.workspace_config.aggregate([
  { $match: { "sensor.battery_pct": { $lt: 40 } } },
  { $project: { _id: 0, ws_code: 1, sensor: "$sensor.id", battery: "$sensor.battery_pct" } }
]).forEach(printjson);

print("--- Sensor-measured occupancy % and average head-count per workspace");
db.occupancy_events.aggregate([
  { $group: { _id: "$ws_code", samples: { $sum: 1 }, occupied: { $sum: { $cond: ["$occupied", 1, 0] } }, avg_people: { $avg: "$people" } } },
  { $project: { samples: 1, avg_people: { $round: ["$avg_people", 1] },
                occupancy_pct: { $round: [{ $multiply: [{ $divide: ["$occupied", "$samples"] }, 100] }, 1] } } },
  { $sort: { occupancy_pct: -1 } }
]).forEach(printjson);

print("--- Ghost bookings check: join sensor data with room capacity from the config ($lookup)");
db.occupancy_events.aggregate([
  { $match: { ws_code: { $regex: /^RM-/ } } },
  { $group: { _id: "$ws_code", max_people: { $max: "$people" } } },
  { $lookup: { from: "workspace_config", localField: "_id", foreignField: "ws_code", as: "cfg" } },
  { $project: { _id: 0, room: "$_id", max_people: 1, max_layout_seats: { $max: { $first: "$cfg.layouts.seats" } } } }
]).forEach(printjson);
