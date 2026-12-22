import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var vm: ParkingViewModel
    @State private var query: String = ""
    @State private var selectedDate: String = VnTime.todayStr()
    @State private var statusFilter: String = "ALL"

    private var dark: Bool { vm.config.darkTheme }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                SurfaceCard(dark: dark) {
                    Text("Tra cứu lịch sử xe")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundColor(AppTheme.text(dark))

                    HStack(spacing: 8) {
                        TextField("Mã thẻ, biển số, STT...", text: $query)
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                            .background(AppTheme.sub(dark))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.border(dark), lineWidth: 1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .onSubmit { runSearch() }
                        Button {
                            runSearch()
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 42)
                                .background(AppTheme.pri)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }

                    HStack(spacing: 6) {
                        chipBtn("Hôm nay", active: selectedDate == VnTime.todayStr()) {
                            selectedDate = VnTime.todayStr()
                            runSearch()
                        }
                        chipBtn("Hôm qua", active: selectedDate == VnTime.daysAgoDateStr(1)) {
                            selectedDate = VnTime.daysAgoDateStr(1)
                            runSearch()
                        }
                        chipBtn("Tất cả ngày", active: selectedDate.isEmpty) {
                            selectedDate = ""
                            runSearch()
                        }
                    }

                    HStack(spacing: 6) {
                        chipBtn("Tất cả", active: statusFilter == "ALL") {
                            statusFilter = "ALL"
                            runSearch()
                        }
                        chipBtn("Đang gửi", active: statusFilter == "IN") {
                            statusFilter = "IN"
                            runSearch()
                        }
                        chipBtn("Đã ra", active: statusFilter == "OUT") {
                            statusFilter = "OUT"
                            runSearch()
                        }
                    }
                }

                HStack {
                    Text("\(vm.historyItems.count) kết quả • \(vm.historySourceLabel)")
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.muted(dark))
                    Spacer()
                    if vm.historyLoading { ProgressView().scaleEffect(0.75) }
                }
                .padding(.horizontal, 4)

                LazyVStack(spacing: 9) {
                    ForEach(vm.historyItems) { s in
                        historyRow(s)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 118)
        }
        .onAppear {
            runSearch()
        }
    }

    private func historyRow(_ s: ParkingSession) -> some View {
        let synced = s.ftpSynced == 1 && s.apiSynced == 1
        return SurfaceCard(dark: dark) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("\(s.dailyStt > 0 ? "#\(s.dailyStt) " : "")\(s.ticketCode)")
                            .font(.system(size: 13.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(AppTheme.priLight)
                        SoftBadge(text: s.status, color: s.status == "IN" ? AppTheme.ok : AppTheme.warn)
                    }
                    if !s.plateNumber.isEmpty {
                        Text("Biển: \(s.plateNumber)")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(AppTheme.text(dark))
                    }
                    Text("Vào: \(s.timeIn)")
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.muted(dark))
                    if let tout = s.timeOut, !tout.isEmpty {
                        Text("Ra: \(tout)")
                            .font(.system(size: 11.5))
                            .foregroundColor(AppTheme.muted(dark))
                    }
                    HStack(spacing: 8) {
                        Text(VnTime.formatVnd(s.fee))
                            .font(.system(size: 12.5, weight: .heavy))
                            .foregroundColor(AppTheme.ok)
                        Text(synced ? "Đã đồng bộ" : "Chờ đẩy Cloud")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(synced ? AppTheme.ok : AppTheme.warn)
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    if !s.imgIn.isEmpty {
                        Button {
                            vm.zoomPhoto = ZoomPhotoTarget(title: "Ảnh VÀO — \(s.ticketCode)", relPath: s.imgIn, image: nil)
                        } label: {
                            Image(systemName: "photo")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(AppTheme.priLight)
                                .frame(width: 44, height: 44)
                                .background(AppTheme.pri.opacity(0.16))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    if !s.imgOut.isEmpty {
                        Button {
                            vm.zoomPhoto = ZoomPhotoTarget(title: "Ảnh RA — \(s.ticketCode)", relPath: s.imgOut, image: nil)
                        } label: {
                            Image(systemName: "photo.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(AppTheme.ok)
                                .frame(width: 44, height: 44)
                                .background(AppTheme.ok.opacity(0.16))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
        }
    }

    private func chipBtn(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: active ? .bold : .semibold))
                .foregroundColor(active ? AppTheme.shopeeLight : AppTheme.muted(dark))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(active ? AppTheme.shopee.opacity(0.16) : AppTheme.sub(dark))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(active ? AppTheme.shopeeLight : AppTheme.border(dark), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }

    private func runSearch() {
        Task {
            await vm.searchHistory(query: query, dateStr: selectedDate, status: statusFilter)
        }
    }
}
