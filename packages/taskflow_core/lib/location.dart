/// Places and location reminders: "when I get to work, remind me to talk to that guy". Pure Dart (the phone's
/// geofencing is in the app; this decides *what* to watch and describes it).
library;

import 'dart:math';

import 'reminder.dart';

/// When a location reminder fires.
enum LocationTrigger {
  /// On arriving at the place.
  arrive,

  /// On leaving the place.
  leave;

  String get label => this == arrive ? 'When I arrive' : 'When I leave';

  /// A short phrase for a notification: "You arrived at Work".
  String describe(String placeName) => this == arrive ? 'You arrived at $placeName' : 'You left $placeName';

  static LocationTrigger? decode(String? text) {
    for (final t in values) {
      if (t.name == text) return t;
    }
    return null;
  }
}

/// Android's geofences work reliably from about this radius; a smaller one can miss you.
const minRadiusMeters = 100;
const maxRadiusMeters = 5000;
const defaultRadiusMeters = 150;

/// For a place that came from a map link or an assistant, where nobody looked at the circle on the map: a little wider.
const defaultLinkRadiusMeters = 200;

/// Android allows 100 geofences per app; leave some room.
const maxWatchedPlaces = 90;

int clampRadius(int meters) => meters.clamp(minRadiusMeters, maxRadiusMeters);

bool validCoordinates(double latitude, double longitude) =>
    latitude.isFinite && longitude.isFinite && latitude >= -90 && latitude <= 90 && longitude >= -180 && longitude <= 180;

/// The distance in metres between two points on the Earth (haversine).
double distanceMeters(double lat1, double lon1, double lat2, double lon2) {
  const radius = 6371000.0;
  double rad(double d) => d * pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLon = rad(lon2 - lon1);
  final a = pow(sin(dLat / 2), 2) + cos(rad(lat1)) * cos(rad(lat2)) * pow(sin(dLon / 2), 2);
  return 2 * radius * asin(min(1.0, sqrt(a)));
}

/// Whether two places are the same one: the same name (any capitals), a few steps apart at most.
bool samePlace(String name1, double lat1, double lon1, String name2, double lat2, double lon2) =>
    name1.trim().toLowerCase() == name2.trim().toLowerCase() && distanceMeters(lat1, lon1, lat2, lon2) <= 25;

/// A point as people read it: `41.0082° N, 28.9784° E`.
String describeCoordinates(double latitude, double longitude) {
  String part(double v, String pos, String neg) => '${v.abs().toStringAsFixed(4)}° ${v >= 0 ? pos : neg}';
  return '${part(latitude, 'N', 'S')}, ${part(longitude, 'E', 'W')}';
}

/// A saved place.
class PlaceRec {
  const PlaceRec({required this.id, required this.name, required this.latitude, required this.longitude, required this.radiusMeters});
  final String id;
  final String name;
  final double latitude;
  final double longitude;
  final int radiusMeters;
}

/// A reminder tied to a place: [taskId] is brought up when the [trigger] happens at [placeId].
class LocationReminderRec {
  const LocationReminderRec({required this.id, required this.taskId, required this.placeId, required this.trigger});
  final String id;
  final String taskId;
  final String placeId;
  final LocationTrigger trigger;
}

/// One task to mention at a watched place.
class WatchedTask {
  const WatchedTask({required this.taskId, required this.title, required this.trigger, this.alert = const TaskAlert()});
  final String taskId;
  final String title;
  final LocationTrigger trigger;
  final TaskAlert alert;

  Map<String, Object?> toJson() => {'taskId': taskId, 'title': title, 'trigger': trigger.name, 'alarm': alert.rings, 'speak': alert.speakTitle};
}

/// A place the phone should watch, and what to say when something happens there.
class WatchedPlace {
  const WatchedPlace({required this.place, required this.tasks});
  final PlaceRec place;
  final List<WatchedTask> tasks;

  /// Which transitions to ask the phone for: arriving, leaving, or both.
  bool get wantsArrive => tasks.any((t) => t.trigger == LocationTrigger.arrive);
  bool get wantsLeave => tasks.any((t) => t.trigger == LocationTrigger.leave);

  Map<String, Object?> toJson() => {
        'id': place.id,
        'name': place.name,
        'lat': place.latitude,
        'lon': place.longitude,
        'radius': clampRadius(place.radiusMeters),
        'tasks': [for (final t in tasks) t.toJson()],
      };
}

/// What to watch: the places that have at least one location reminder on a task that is still open (titles by
/// task id in [openTasks], how each one alerts in [alerts]). A completed or deleted task, a place that is gone, or a place with bad coordinates is
/// left out. At most [maxWatchedPlaces] places, in the order of [places].
List<WatchedPlace> planWatchedPlaces({
  required List<PlaceRec> places,
  required List<LocationReminderRec> reminders,
  required Map<String, String> openTasks,
  Map<String, TaskAlert> alerts = const {},
  int limit = maxWatchedPlaces,
}) {
  final out = <WatchedPlace>[];
  for (final place in places) {
    if (out.length >= limit) break;
    if (!validCoordinates(place.latitude, place.longitude)) continue;
    final tasks = <WatchedTask>[
      for (final r in reminders)
        if (r.placeId == place.id && openTasks.containsKey(r.taskId))
          WatchedTask(taskId: r.taskId, title: openTasks[r.taskId]!, trigger: r.trigger, alert: alerts[r.taskId] ?? const TaskAlert()),
    ];
    if (tasks.isNotEmpty) out.add(WatchedPlace(place: place, tasks: tasks));
  }
  return out;
}

/// A point read from a map link, with the place's name when the link has one.
class MapLink {
  const MapLink({required this.latitude, required this.longitude, this.name});
  final double latitude;
  final double longitude;
  final String? name;

  /// The name, or the coordinates when the link has none.
  String get label => name ?? '${latitude.toStringAsFixed(5)}, ${longitude.toStringAsFixed(5)}';
}

const _number = r'(-?\d{1,3}(?:\.\d+)?)';
final _googleHost = RegExp(r'^(?:www\.|maps\.)?google\.(?:com?\.)?[a-z]{2,3}$');
final _pin = RegExp('!3d$_number!4d$_number');
final _viewport = RegExp('/@$_number,$_number');
final _pair = RegExp('^(?:loc:)?\\s*$_number\\s*,\\s*$_number\\s*(?:\\(([^)]*)\\))?\$');

/// Google's short links (`maps.app.goo.gl/...`) hold no coordinates: only opening them on the internet tells where
/// they lead.
bool isShortMapLink(String text) {
  final u = Uri.tryParse(text.trim());
  if (u == null) return false;
  return u.host == 'maps.app.goo.gl' || (u.host == 'goo.gl' && u.path.startsWith('/maps'));
}

/// Reads the point out of a Google Maps link or a `geo:` link, without the internet. Null when [text] is something
/// else, or a link with no coordinates in it.
MapLink? parseMapLink(String text) {
  final raw = text.trim();
  final Uri u;
  final Map<String, String> query;
  final List<String> segments;
  try {
    u = Uri.parse(raw);
    query = u.queryParameters;
    segments = u.pathSegments;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null; // broken %-escapes
  }

  MapLink? point(String? lat, String? lon, [String? name]) {
    final a = double.tryParse(lat ?? ''), b = double.tryParse(lon ?? '');
    if (a == null || b == null || !validCoordinates(a, b)) return null;
    final clean = name?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    // A dropped pin is "named" by its own coordinates: that is no name.
    return MapLink(latitude: a, longitude: b, name: clean.isEmpty || clean.contains('°') || _pair.hasMatch(clean) ? null : clean);
  }

  MapLink? pair(String? s, [String? name]) {
    final m = s == null ? null : _pair.firstMatch(s);
    return m == null ? null : point(m[1], m[2], m[3] ?? name);
  }

  if (u.scheme == 'geo') {
    // geo:0,0?q=lat,lon(Label) is how apps pass a named point.
    // geo:0,0?q=Some address is a search, not a point.
    final at = pair(query['q']) ?? pair(u.path.split(';').first);
    return at == null || (at.latitude == 0 && at.longitude == 0) ? null : at;
  }
  if (u.scheme != 'https' && u.scheme != 'http') return null;
  final host = u.host.toLowerCase();
  if (!_googleHost.hasMatch(host)) return null;
  if (!host.startsWith('maps.') && (segments.isEmpty || segments.first != 'maps')) return null;

  final placeAt = segments.indexOf('place');
  final name = placeAt >= 0 && placeAt + 1 < segments.length ? segments[placeAt + 1].replaceAll('+', ' ') : null;
  // The pin itself is in !3d..!4d..; the @.. part is only the middle of the screen, so it comes last.
  final pins = _pin.allMatches(raw.replaceAll('%21', '!')).toList();
  if (pins.isNotEmpty) return point(pins.last[1], pins.last[2], name);
  for (final key in const ['q', 'query', 'destination', 'daddr', 'll']) {
    final hit = pair(query[key], name);
    if (hit != null) return hit;
  }
  for (final s in segments) {
    final hit = s.startsWith('@') ? null : pair(s.replaceAll('+', ' '), name);
    if (hit != null) return hit;
  }
  final view = _viewport.firstMatch(raw);
  return view == null ? null : point(view[1], view[2], name);
}
