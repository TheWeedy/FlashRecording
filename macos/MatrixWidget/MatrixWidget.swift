import SwiftUI
import WidgetKit

private struct Snapshot: TimelineEntry {
    let date = Date()
    let groups: [MatrixStore.Group]?
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Snapshot {
        Snapshot(groups: ["整理项目资料", "阅读计划", "回复邮件", "周末安排"].enumerated().map {
            .init(count: 1, tasks: [.init(id: Int64($0.offset + 1), title: $0.element)])
        })
    }

    func getSnapshot(in context: Context, completion: @escaping (Snapshot) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        MatrixStore.read { completion(Snapshot(groups: $0)) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Snapshot>) -> Void) {
        MatrixStore.read { groups in
            let retry: TimelineReloadPolicy = groups == nil ? .after(Date().addingTimeInterval(900)) : .never
            completion(Timeline(entries: [Snapshot(groups: groups)], policy: retry))
        }
    }
}

private struct MatrixView: View {
    let snapshot: Snapshot
    @Environment(\.widgetFamily) private var family
    private let titles: [LocalizedStringKey] = ["重要且紧急", "重要不紧急", "不重要但紧急", "不重要不紧急"]
    @Environment(\.colorScheme) private var scheme
    private var colors: [Color] {
        scheme == .dark
            ? [Color(red: 1, green: 0.39, blue: 0.43), .orange,
               Color(red: 0.39, green: 0.57, blue: 1), .mint]
            : [Color(red: 0.78, green: 0.10, blue: 0.18), Color(red: 0.65, green: 0.35, blue: 0),
               Color(red: 0.13, green: 0.32, blue: 0.80), Color(red: 0, green: 0.46, blue: 0.36)]
    }
    private var compact: Bool { family == .systemMedium }
    private var line: some View { Color.primary.opacity(0.12) }
    private func link(_ path: String) -> URL { URL(string: "recordmytime://matrix/" + path)! }

    private func cell(_ index: Int) -> some View {
        let group = snapshot.groups?[index]
        return GeometryReader { proxy in
            let limit = max(1, Int((proxy.size.height - (compact ? 20 : 30)) / (compact ? 15 : 21)))
            VStack(alignment: .leading, spacing: 0) {
                Link(destination: link("quad/\(index)")) {
                    HStack(spacing: 4) {
                        Text(titles[index]).fontWeight(.bold)
                        Spacer(minLength: 0)
                        if let group, group.count > 0 {
                            Text(String(group.count)).monospacedDigit().font(.caption)
                        }
                    }
                    .foregroundStyle(colors[index])
                    .frame(height: compact ? 17 : 24)
                }
                ForEach(Array((group?.tasks ?? []).prefix(limit))) { task in
                    Link(destination: link("task/\(task.id)")) {
                        Text(task.title.isEmpty ? "无标题" : task.title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: compact ? 15 : 21)
                            .privacySensitive()
                    }
                }
                if group?.count == 0 {
                    Text("暂无待办").foregroundStyle(.secondary).font(.caption)
                }
            }
            .lineLimit(1)
            .font(.system(size: compact ? 11 : 13, weight: .medium))
        }
        .padding(.horizontal, compact ? 10 : 13)
        .padding(.vertical, compact ? 2 : 6)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Link(destination: link("open")) {
                    Text("四象限").font(.system(size: compact ? 14 : 17, weight: .bold))
                }
                Spacer()
                Link(destination: link("add")) {
                    Image(systemName: "plus").font(.headline).frame(width: 26, height: 26)
                }.accessibilityLabel("新建任务")
            }.padding(.horizontal, 13).frame(height: compact ? 30 : 40)
            line.frame(height: 1)
            if snapshot.groups == nil {
                Link(destination: link("open")) {
                    Text("打开应用，载入四象限任务").font(.callout)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 0) { cell(0); line.frame(width: 1); cell(1) }
                line.frame(height: 1)
                HStack(spacing: 0) { cell(2); line.frame(width: 1); cell(3) }
            }
        }
        .foregroundStyle(.primary)
        .containerBackground(for: .widget) { scheme == .dark ? Color(white: 0.155) : Color.white }
        .widgetURL(link("open"))
    }
}

@main
struct MatrixWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MatrixStore.kind, provider: Provider()) { entry in
            MatrixView(snapshot: entry)
        }
        .configurationDisplayName("四象限")
        .description("查看未完成的任务，点击象限或任务打开详情。")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
