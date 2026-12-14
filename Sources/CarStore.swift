import SwiftUI
import CoreLocation

// MARK: - 数据项

struct CarItem: Identifiable {
    let id: String
    let name: String
    let unit: String
    let symbol: String
}

let carItems: [CarItem] = [
    CarItem(id: "obd_speed",        name: "车速",       unit: "km/h", symbol: "speedometer"),
    CarItem(id: "obd_rpm",          name: "转速",       unit: "rpm",  symbol: "gauge"),
    CarItem(id: "obd_coolant",      name: "水温",       unit: "°C",   symbol: "thermometer"),
    CarItem(id: "obd_throttle",     name: "节气门",     unit: "%",    symbol: "wind"),
    CarItem(id: "obd_map",          name: "进气压力",   unit: "kPa",  symbol: "arrow.down.circle"),
    CarItem(id: "obd_load",         name: "发动机负荷", unit: "%",    symbol: "chart.bar.fill"),
    CarItem(id: "obd_timing",       name: "点火提前角", unit: "°",    symbol: "bolt.fill"),
    CarItem(id: "obd_voltage",      name: "电瓶电压",   unit: "V",    symbol: "battery.100"),
    CarItem(id: "obd_maf",          name: "空气流量",   unit: "g/s",  symbol: "wind.snow"),
    CarItem(id: "obd_fuel_liters",  name: "油量",       unit: "L",    symbol: "drop.fill"),
    CarItem(id: "obd_odometer",     name: "总里程",     unit: "km",   symbol: "map")
]

// MARK: - 行程

struct Trip: Identifiable {
    let id: String
    let start: String
    let end: String
    let startTs: Double
    let endTs: Double
    let durationMin: Int
    let distanceKm: Double
    let maxSpeed: Double
    let avgSpeed: Double
    let maxCoolant: Double
    let minVoltage: Double
    let file: String
}

struct MonthStat: Identifiable {
    let ym: String
    let trips: Int
    let km: Double
    let hours: Double
    let avgSpeed: Double
    let maxSpeed: Double
    let l100: Double?

    var id: String { ym }
    var monthNumber: String {
        let p = ym.split(separator: "-")
        return p.count == 2 ? String(Int(p[1]) ?? 0) : ym
    }
    var year: String {
        let p = ym.split(separator: "-")
        return p.count == 2 ? String(p[0]) : ""
    }
}

struct TireInfo: Identifiable, Codable {
    let slot: Int
    let name: String
    let kpa: Double
    let tempC: Double
    let battery: Double
    let alarm: String
    var id: Int { slot }
    var ok: Bool { alarm.isEmpty || alarm == "正常" }
    var bar: Double { kpa / 100.0 }
}

struct DtcItem: Identifiable {
    let id = UUID()
    let code: String
    let desc: String
    let title: String
    let causes: String
    let checks: String
}

private struct HAPoint: Decodable {
    let state: String
}

private struct HAStateResp: Decodable {
    let state: String
}

// MARK: - 数据层

struct DayKm: Identifiable {
    let id = UUID()
    let md: String
    let weekday: String
    let km: Double
    let sec: Int
    let isToday: Bool
}

@MainActor
final class CarStore: ObservableObject {

    @Published var values: [String: String] = [:]
    @Published var connected = false
    @Published var message = ""
    @Published var lastUpdate: Date? = nil
    @Published var dataTs: Date? = nil     // 最后一条采样的时间（服务端 ts）

    @Published var tires: [TireInfo] = []
    @Published var tiresStale = false          // true = 当前显示的是上次缓存的数据
    @Published var tiresCachedAt: Date? = nil  // 缓存时间
    @Published var trips: [Trip] = []
    @Published var weekKm: [DayKm] = []
    @Published var weekTotal: Double = 0
    @Published var weekAvg: Double = 0
    @Published var weekSecTotal: Int = 0
    @Published var weekSecAvg: Int = 0
    private var lastWeekLoad: Date?
    @Published var maint: MaintInfo? = nil
    @Published var refuelItems: [RefuelItem] = []
    private var lastRefuelLoad: Date?
    private var lastMaintLoad: Date?
    @Published var dtcItems: [DtcItem] = []
    @Published var dtcAt: Date? = nil
    @Published var tripsLoading = false
    @Published var tripsError = ""
    @Published var monthly: [MonthStat] = []
    @Published var monthlyLoading = false
    @Published var monthlyError = ""

    // 定位
    @Published var lat: Double = 0
    @Published var lon: Double = 0
    @Published var locAddress: String = ""
    @Published var locStatus: String = ""
    private var lastGeocode: Date? = nil
    private var geocoderBusy = false

    private var loop: Task<Void, Never>?
    private var lastErr = ""
    private var reachable = false

    var base: String {
        var s = (UserDefaults.standard.string(forKey: "base") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        let low = s.lowercased()
        if !low.hasPrefix("http://") && !low.hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    var token: String {
        (UserDefaults.standard.string(forKey: "token") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var configured: Bool { !base.isEmpty && !token.isEmpty }

    // MARK: 轮询

    func start() {
        restoreTireCacheIfNeeded()
        stop()
        loop = Task { @MainActor in
            while !Task.isCancelled {
                await refresh()
                let interval: UInt64 = {
                    switch driveState {
                    case .driving, .idle: return 2_000_000_000
                    case .off:            return 8_000_000_000
                    case .offline:        return 15_000_000_000
                    }
                }()
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    // MARK: 加油记录
    func loadRefuel(force: Bool = false) async {
        guard configured else { return }
        if !force, let t = lastRefuelLoad, Date().timeIntervalSince(t) < 120 { return }
        guard let url = URL(string: base + "/api/refuel/list?limit=100") else { return }
        do {
            let (data, http) = try await Net.get(url, token: token)
            guard http.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = root["items"] else { return }
            let rowsData = try JSONSerialization.data(withJSONObject: arr)
            let rows = try JSONDecoder().decode([RefuelItem].self, from: rowsData)
            await MainActor.run {
                self.refuelItems = rows
                self.lastRefuelLoad = Date()
            }
        } catch { }
    }

    // MARK: 保养提醒
    func loadMaint(force: Bool = false) async {
        guard configured else { return }
        if !force, let t = lastMaintLoad, Date().timeIntervalSince(t) < 300 { return }
        guard let url = URL(string: base + "/api/maint") else { return }
        do {
            let (data, http) = try await Net.get(url, token: token)
            guard http.statusCode == 200 else { return }
            let m = try JSONDecoder().decode(MaintInfo.self, from: data)
            await MainActor.run {
                self.maint = m
                self.lastMaintLoad = Date()
            }
        } catch { }
    }

    func refresh() async {
        await loadWeekKm()
        guard configured else {
            message = "请到「设置」填写服务地址和令牌"
            connected = false
            return
        }
        guard let url = URL(string: base + "/api/live") else {
            lastErr = "地址格式不对：" + base
            message = lastErr
            connected = false
            return
        }
        lastErr = ""
        do {
            let (data, http) = try await Net.get(url, token: token)
            if http.statusCode == 401 {
                lastErr = "令牌不对，请到网页「设备」页重新复制"
                message = lastErr
                connected = false
                return
            }
            guard http.statusCode == 200 else {
                lastErr = "服务返回 " + String(http.statusCode)
                message = lastErr
                connected = false
                return
            }
            guard let d = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            reachable = true
            connected = true
            if let t = d["ts"] as? NSNumber, t.doubleValue > 0 {
                dataTs = Date(timeIntervalSince1970: t.doubleValue / 1000)
            }
            applyLive(d)
            lastUpdate = Date()
            message = values["obd_speed"] == nil
                ? "服务已连上，但还没有车辆数据（车机未上报）"
                : ""
        } catch {
            connected = false
            reachable = false
            lastErr = error.localizedDescription
            message = "连不上服务：" + lastErr
        }
    }

    /// 把 /api/live 的返回填进 values（沿用旧键名，界面不用改）
    private func applyLive(_ d: [String: Any]) {
        func put(_ key: String, _ v: Any?) {
            guard let v = v, !(v is NSNull) else { return }
            if let n = v as? NSNumber {
                values[key] = Self.fmt(n.doubleValue)
            } else if let s = v as? String, !s.isEmpty, s != "None" {
                values[key] = s
            }
        }
        put("obd_rpm", d["rpm"])
        put("obd_speed", d["speed"])
        put("obd_coolant", d["coolant"])
        put("obd_voltage", d["voltage"])
        put("obd_fuel_liters", d["fuel"])
        put("obd_odometer", d["odo"])
        put("obd_throttle", d["throttle"])
        put("obd_map", d["map"])
        put("obd_load", d["eng_load"])
        put("obd_timing", d["timing"])
        values["obd_state"] = (d["online"] as? Bool ?? false) ? "已连接" : "离线"

        // 今日里程 / 上次加油
        if let today = d["today"] as? [String: Any] {
            let km = Self.dbl(today["distance_km"])
            let n = Int(Self.dbl(today["trips"]))
            values["today_km"] = n > 0 ? String(format: "%.1f", km) : "0"
        } else {
            values["today_km"] = "--"
        }
        if let rf = d["refuel"] as? [String: Any], Self.dbl(rf["odo"]) > 0 {
            values["refuel_odo"] = String(format: "%.0f", Self.dbl(rf["odo"]))
            // 里程小于加油时里程（数据错乱）不给负数
            if let since = rf["since_km"] as? NSNumber, since.doubleValue >= 0 {
                values["refuel_km"] = String(format: "%.1f", since.doubleValue)
            } else {
                values["refuel_km"] = "--"
            }
        } else {
            values["refuel_km"] = "--"
            values["refuel_odo"] = "--"
        }

        // 故障码
        if let dtc = d["dtc"] as? [String: Any], let codes = dtc["codes"] as? [[String: Any]] {
            let list = codes.compactMap { $0["code"] as? String }
            values["dtc_count"] = String(list.count)
            values["dtc_list"] = list.joined(separator: "、")
            dtcItems = codes.map { c in
                DtcItem(code: (c["code"] as? String) ?? "",
                        desc: (c["desc"] as? String) ?? "",
                        title: (c["title"] as? String) ?? "",
                        causes: (c["causes"] as? String) ?? "",
                        checks: (c["checks"] as? String) ?? "")
            }
            if let t = dtc["ts"] as? NSNumber { dtcAt = Date(timeIntervalSince1970: t.doubleValue / 1000) }
        } else {
            dtcItems = []
            values["dtc_count"] = "0"
            values["dtc_list"] = ""
        }

        // 定位
        if let loc = d["location"] as? [String: Any] {
            let la = Self.dbl(loc["lat"])
            let lo = Self.dbl(loc["lon"])
            if la != 0 || lo != 0 {
                lat = la
                lon = lo
                locStatus = "已定位"
                geocode()
            }
        } else if lat == 0 && lon == 0 {
            locStatus = "等待定位数据"
        }

        // 胎压
        if let tireDict = d["tires"] as? [String: Any] {
            let order = ["fl", "fr", "rl", "rr"]
            let names = ["左前", "右前", "左后", "右后"]
            var out: [TireInfo] = []
            for (i, key) in order.enumerated() {
                guard let t = tireDict[key] as? [String: Any] else { continue }
                let kpa = Self.dbl(t["kpa"])
                if kpa <= 0 { continue }
                out.append(TireInfo(
                    slot: i,
                    name: names[i],
                    kpa: kpa,
                    tempC: Self.dbl(t["temp"]),
                    battery: Self.dbl(t["battery"]),
                    alarm: (t["alarm"] as? String) ?? ""
                ))
            }
            if !out.isEmpty {
                tires = out
                tiresStale = false
                tiresCachedAt = Date()
                Self.saveTireCache(out)
            }
        }
        if tires.isEmpty {
            restoreTireCacheIfNeeded()
        }
    }

    static func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    static func dbl(_ v: Any?) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) ?? 0 }
        return 0
    }




    // MARK: 胎压本地缓存

    private static let tireCacheKey = "tireCache_v1"

    private static func saveTireCache(_ list: [TireInfo]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: tireCacheKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: tireCacheKey + "_at")
    }

    static func loadTireCache() -> (info: [TireInfo], at: Date)? {
        guard let data = UserDefaults.standard.data(forKey: tireCacheKey),
              let list = try? JSONDecoder().decode([TireInfo].self, from: data),
              !list.isEmpty else { return nil }
        let ts = UserDefaults.standard.double(forKey: tireCacheKey + "_at")
        let at = ts > 0 ? Date(timeIntervalSince1970: ts) : Date()
        return (list, at)
    }

    /// 启动时先把缓存显示出来，等新数据到了再覆盖
    func restoreTireCacheIfNeeded() {
        if tires.isEmpty, let cached = Self.loadTireCache() {
            tires = cached.info
            tiresCachedAt = cached.at
            tiresStale = true
        }
    }



    // MARK: 连接测试

    func testConnection() async {
        guard configured else { message = "请先填写服务地址和令牌"; return }
        guard let url = URL(string: base + "/api/health") else { message = "地址格式不对"; return }
        do {
            let (data, http) = try await Net.get(url, token: token)
            if http.statusCode == 200,
               let d = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let v = (d["version"] as? String) ?? "?"
                message = "连接正常 · 服务 v" + v
                connected = true
                reachable = true
            } else {
                message = "服务返回 " + String(http.statusCode)
                connected = false
            }
        } catch {
            message = "连不上：" + error.localizedDescription
            connected = false
        }
    }



    // MARK: 月度报告

    /// 近 12 个自然月汇总：次数 / 里程 / 时长 / 平均速度 / 最高速度 / 平均油耗
    func loadMonthly() async {
        guard configured, let url = URL(string: base + "/api/trips/monthly?months=12") else {
            monthlyError = "未配置"
            return
        }
        monthlyLoading = true
        monthlyError = ""
        defer { monthlyLoading = false }
        do {
            let (data, http) = try await Net.get(url, token: token)
            guard http.statusCode == 200 else {
                monthlyError = "服务返回 " + String(http.statusCode)
                return
            }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["months"] as? [[String: Any]] else {
                monthlyError = "数据格式不对"
                return
            }
            monthly = rows.compactMap { r in
                guard let ym = r["ym"] as? String else { return nil }
                return MonthStat(ym: ym,
                                 trips: Int(Self.dbl(r["trips"])),
                                 km: Self.dbl(r["km"]),
                                 hours: Self.dbl(r["hours"]),
                                 avgSpeed: Self.dbl(r["avg_speed"]),
                                 maxSpeed: Self.dbl(r["max_speed"]),
                                 l100: (r["l100"] as? NSNumber)?.doubleValue)
            }
            if monthly.isEmpty { monthlyError = "暂无数据" }
        } catch {
            if error is CancellationError { return }
            monthlyError = "加载失败：" + error.localizedDescription
        }
    }

    // MARK: 行程列表

    func loadTrips() async {
        guard configured else { tripsError = "未配置"; return }
        tripsLoading = true
        tripsError = ""
        defer { tripsLoading = false }

        // 只看近 7 天（含今天）：date_from = 今天 - 6 天
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let from = df.string(from: Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date())
        guard let url = URL(string: base + "/api/trips?limit=300&date_from=" + from) else {
            tripsError = "地址格式不对"
            return
        }
        do {
            let (data, http) = try await Net.get(url, token: token)
            guard http.statusCode == 200 else {
                tripsError = "服务返回 " + String(http.statusCode)
                return
            }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["trips"] as? [[String: Any]] else {
                tripsError = "数据格式不对"
                return
            }
            let cal = Calendar.current
            let hhmm = DateFormatter(); hhmm.dateFormat = "HH:mm"
            let mdhm = DateFormatter(); mdhm.dateFormat = "MM-dd HH:mm"
            let md = DateFormatter(); md.dateFormat = "MM-dd"

            // 统一规则：今天「今天 HH:mm」/ 昨天「昨天 HH:mm」/ 更早「MM-dd HH:mm」
            func label(_ d: Date) -> String {
                if cal.isDateInToday(d) { return "今天 " + hhmm.string(from: d) }
                if cal.isDateInYesterday(d) { return "昨天 " + hhmm.string(from: d) }
                return mdhm.string(from: d)
            }

            var out: [Trip] = []
            for r in rows {
                let st = Self.dbl(r["start_ts"])
                let et = Self.dbl(r["end_ts"])
                guard st > 0 else { continue }
                let sDate = Date(timeIntervalSince1970: st / 1000.0)
                let eDate = Date(timeIntervalSince1970: max(et, st) / 1000.0)
                let startText = label(sDate)
                let sameDay = cal.isDate(sDate, inSameDayAs: eDate)
                // 同一天结束时间只写 HH:mm，跨天才带日期
                let endText = sameDay ? hhmm.string(from: eDate) : md.string(from: eDate) + " " + hhmm.string(from: eDate)
                out.append(Trip(
                    id: String(Int(Self.dbl(r["id"]))),
                    start: startText,
                    end: endText,
                    startTs: st,
                    endTs: et,
                    durationMin: Int(Self.dbl(r["duration_s"]) / 60.0),
                    distanceKm: Self.dbl(r["distance_km"]),
                    maxSpeed: Self.dbl(r["max_speed"]),
                    avgSpeed: Self.dbl(r["avg_speed"]),
                    maxCoolant: Self.dbl(r["max_coolant"]),
                    minVoltage: Self.dbl(r["min_voltage"]),
                    file: (r["csv_name"] as? String) ?? ""
                ))
            }
            trips = out.sorted { $0.startTs > $1.startTs }
            if trips.isEmpty { tripsError = "暂无行程" }
        } catch {
            if error is CancellationError { return }
            tripsError = "加载失败：" + error.localizedDescription
        }
    }

    /// 行程曲线：从服务端拉降采样序列
    private func tripSeries(_ trip: Trip) async -> [[String: Any]] {
        guard configured, let url = URL(string: base + "/api/trips/" + trip.id + "?track=grasp") else { return [] }
        do {
            let (data, http) = try await Net.get(url, token: token)
            guard http.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let series = root["series"] as? [[String: Any]] else { return [] }
            return series
        } catch {
            return []
        }
    }



    /// 行程详情：一次请求拿到车速曲线 + GPS 轨迹
    func tripDetail(_ trip: Trip) async -> (speeds: [Double], track: [TrackPoint]) {
        guard configured, let url = URL(string: base + "/api/trips/" + trip.id + "?track=grasp") else { return ([], []) }
        do {
            let (data, http) = try await Net.get(url, token: token)
            guard http.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ([], [])
            }
            let series = (root["series"] as? [[String: Any]]) ?? []
            let speeds = series.compactMap { ($0["speed"] as? NSNumber)?.doubleValue }
            let raw = (root["track"] as? [[String: Any]]) ?? []
            let track: [TrackPoint] = raw.compactMap { p in
                // 底图是高德瓦片(GCJ-02)，必须用 GCJ 坐标，才能和网页端完全一致
                let lat = (p["lat"] as? NSNumber)?.doubleValue ?? (p["wgs_lat"] as? NSNumber)?.doubleValue
                let lon = (p["lon"] as? NSNumber)?.doubleValue ?? (p["wgs_lon"] as? NSNumber)?.doubleValue
                guard let la = lat, let lo = lon, abs(la) <= 90, abs(lo) <= 180, !(la == 0 && lo == 0) else { return nil }
                let brk = (p["brk"] as? NSNumber)?.boolValue ?? (p["brk"] as? Bool) ?? false
                return TrackPoint(ts: (p["ts"] as? NSNumber)?.doubleValue ?? 0,
                                  lat: la, lon: lo,
                                  speed: (p["speed"] as? NSNumber)?.doubleValue ?? 0,
                                  rpm: (p["rpm"] as? NSNumber)?.doubleValue ?? 0,
                                  coolant: (p["coolant"] as? NSNumber)?.doubleValue ?? 0,
                                  brk: brk)
            }
            return (speeds, track)
        } catch {
            return ([], [])
        }
    }

    /// 近 7 天每日里程（含今天）。轮询很频繁，这里自己限流：5 分钟最多拉一次
    func loadWeekKm(force: Bool = false) async {
        if !force, let t = lastWeekLoad, Date().timeIntervalSince(t) < 300 { return }
        guard configured, let url = URL(string: base + "/api/stats/week?days=7&include_today=1") else { return }
        lastWeekLoad = Date()
        do {
            let (data, http) = try await Net.get(url, token: token)
            guard http.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = root["days"] as? [[String: Any]] else { return }
            let list: [DayKm] = arr.map { d in
                DayKm(md: (d["md"] as? String) ?? "",
                      weekday: (d["weekday"] as? String) ?? "",
                      km: (d["km"] as? NSNumber)?.doubleValue ?? 0,
                      sec: (d["sec"] as? NSNumber)?.intValue ?? 0,
                      isToday: (d["is_today"] as? NSNumber)?.boolValue ?? false)
            }
            self.weekKm = list
            self.weekTotal = (root["total_km"] as? NSNumber)?.doubleValue ?? 0
            self.weekAvg = (root["avg_km"] as? NSNumber)?.doubleValue ?? 0
            self.weekSecTotal = (root["total_s"] as? NSNumber)?.intValue ?? 0
            self.weekSecAvg = (root["avg_s"] as? NSNumber)?.intValue ?? 0
        } catch {
        }
    }

    /// 行程曲线：从车况服务拉降采样序列
    func tripSpeeds(_ trip: Trip) async -> [Double] {
        let series = await tripSeries(trip)
        return series.compactMap { $0["speed"] as? NSNumber }.map { $0.doubleValue }
    }



    private func parseSpeedCsv(_ text: String) -> [Double] {
        var out: [Double] = []
        for line in text.components(separatedBy: "\n") {
            let parts = line.split(separator: ",")
            guard parts.count >= 4, Double(parts[1]) != nil else { continue }
            if let v = Double(parts[3]) { out.append(v) }
        }
        return out
    }

    /// 某段行程内某项数据的采样值
    func tripSamples(_ trip: Trip, key: String) async -> [Double] {
        let series = await tripSeries(trip)
        return series.compactMap { ($0[key] as? NSNumber)?.doubleValue }
    }



    // MARK: 定位


    private func geocode() {
        if geocoderBusy { return }
        if let t = lastGeocode, Date().timeIntervalSince(t) < 120 { return }
        geocoderBusy = true
        lastGeocode = Date()

        // 优先用服务端高德逆地理（GCJ 坐标，和网页同源）
        let g = wgs2gcj(lat, lon)
        if !base.isEmpty,
           let url = URL(string: base + "/api/geo?lat=" + String(format: "%.6f", g.0) + "&lon=" + String(format: "%.6f", g.1)) {
            Task { [weak self] in
                guard let self else { return }
                if let (data, http) = try? await Net.get(url, token: self.token),
                   http.statusCode == 200,
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (root["ok"] as? Bool) == true,
                   let addr = root["address"] as? String, !addr.isEmpty {
                    await MainActor.run {
                        self.locAddress = addr
                        self.geocoderBusy = false
                    }
                    return
                }
                await MainActor.run { self.appleGeocode() }
            }
            return
        }
        appleGeocode()
    }

    /// 兜底：苹果本地逆地理（WGS）
    private func appleGeocode() {
        let loc = CLLocation(latitude: lat, longitude: lon)
        CLGeocoder().reverseGeocodeLocation(loc) { placemarks, _ in
            Task { @MainActor in
                if let p = placemarks?.first {
                    let parts = [p.administrativeArea, p.locality, p.subLocality, p.name]
                        .compactMap { $0 }
                    if !parts.isEmpty { self.locAddress = parts.joined(separator: " ") }
                }
                self.geocoderBusy = false
            }
        }
    }

    private func dbl(_ any: Any?) -> Double {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) ?? 0 }
        return 0
    }

    // MARK: 取值

    func number(_ key: String) -> Double? {
        guard let s = values[key], let d = Double(s) else { return nil }
        return d
    }

    var speed: Double { number("obd_speed") ?? 0 }
    var rpm: Double { number("obd_rpm") ?? 0 }
    var coolant: Double { number("obd_coolant") ?? 0 }
    var throttle: Double { number("obd_throttle") ?? 0 }
    var map: Double { number("obd_map") ?? 0 }
    var load: Double { number("obd_load") ?? 0 }
    var timing: Double { number("obd_timing") ?? 0 }
    var volt: Double { number("obd_voltage") ?? 0 }
    var maf: Double { number("obd_maf") ?? 0 }
    var fuel: Double { number("obd_fuel_liters") ?? 0 }

    var speedOpt: Double?   { number("obd_speed") }
    var rpmOpt: Double?     { number("obd_rpm") }
    var coolantOpt: Double? { number("obd_coolant") }
    var throttleOpt: Double?{ number("obd_throttle") }
    var mapOpt: Double?     { number("obd_map") }
    var loadOpt: Double?    { number("obd_load") }
    var timingOpt: Double?  { number("obd_timing") }
    var voltOpt: Double?    { number("obd_voltage") }
    var fuelOpt: Double?    { number("obd_fuel_liters") }

    var obdState: String { values["obd_state"] ?? "未连接" }
    /// 车辆状态四态：数据超时 → 离线；车速判断行驶；转速+电压判断发动机是否运转
    enum DriveState { case offline, off, idle, driving }

    var driveState: DriveState {
        guard let t = dataTs else { return .offline }
        if Date().timeIntervalSince(t) > 300 { return .offline }   // 5 分钟没新数据
        if speed > 1 { return .driving }
        if rpm > 0 && volt >= 13.2 { return .idle }   // 发动机在转但没动
        return .off
    }

    /// 总览标题用：离线 / 已熄火 / 怠速中 / 行驶中
    var driveText: String {
        switch driveState {
        case .offline: return "离线"
        case .off:     return "已熄火"
        case .idle:    return "怠速中"
        case .driving: return "行驶中"
        }
    }

    var driving: Bool { driveState == .driving }

    /// 与网页端一致：显示最后一条采样的日期时间（数据本身的时间，不是请求时间）
    var updatedText: String {
        guard let t = dataTs else { return "尚未更新" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return "最后更新 " + f.string(from: t)
    }
}
