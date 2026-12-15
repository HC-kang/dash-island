import SwiftUI

struct PassWallet: View {
    let row: StatusExport.Account
    let example: Bool
    @Binding var passes: [ResetPass]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VendorLogoView(vendorID: row.vendor, size: 23)
                Text(row.label).font(.title2.bold()).lineLimit(1)
                if example { Text("Example").foregroundStyle(.orange) }
                Spacer()
                Menu {
                    ForEach(ResetPass.Scope.allCases.filter { $0 != .fable || row.vendor == "claude" }, id: \.self) { scope in
                        Button(scope.title) { passes.append(.init(scope: scope, count: 1)) }
                    }
                } label: { Label("Add pass", systemImage: "plus") }.fixedSize()
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if passes.isEmpty {
                        ForEach(row.passes ?? []) { pass in
                            HStack {
                                Image(systemName: "ticket.fill").foregroundStyle(IslandColor.liveTeal)
                                Text(pass.scope.title)
                                Spacer()
                                Text("× \(pass.count)")
                            }.padding().background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 13))
                        }
                        if row.passes?.isEmpty != false { Text("No pass information").foregroundStyle(.secondary) }
                    }
                    ForEach($passes) { $pass in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "ticket.fill").foregroundStyle(IslandColor.liveTeal)
                                Text(pass.scope.title).fontWeight(.semibold)
                                Spacer()
                                Stepper("× \(pass.count)", value: $pass.count, in: 1...999).fixedSize()
                                Button { let id = pass.id; passes.removeAll { $0.id == id } } label: {
                                    Image(systemName: "minus.circle")
                                }.buttonStyle(.plain).help("Remove pass")
                            }
                            HStack {
                                Toggle("Expiry", isOn: Binding(get: { pass.expiry != nil }, set: {
                                    pass.expiry = $0 ? Date().addingTimeInterval(86400) : nil
                                }))
                                if let expiry = Binding($pass.expiry) {
                                    DatePicker("Expiry", selection: expiry, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                                }
                            }
                        }.padding(14).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 0, maxHeight: .infinity)
            Text("Manual entries replace the reported list. Update them after use. This does not redeem passes.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(22)
    }
}
