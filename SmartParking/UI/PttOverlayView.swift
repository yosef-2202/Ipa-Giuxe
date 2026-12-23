import SwiftUI

struct PttOverlayView: View {
    @EnvironmentObject var vm: ParkingViewModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 7) {
            if vm.pttRecording {
                Text(String(format: "● Đang nói %.1fs / 12s • Thả để gửi", vm.pttRecordSeconds))
                    .font(.system(size: 11.5, weight: .heavy))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppTheme.err)
                    .clipShape(Capsule())
                    .shadow(radius: 6)
            }

            HStack(spacing: 8) {
                Button {
                    vm.showPttSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Text(vm.config.pttMuted ? "🔇" : "🔊")
                        Text(vm.pttTargetLabel)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.76))
                    .clipShape(Capsule())
                }

                Image(systemName: "mic.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 64, height: 64)
                    .background(vm.pttRecording ? AppTheme.err : AppTheme.pri)
                    .clipShape(Circle())
                    .shadow(color: (vm.pttRecording ? AppTheme.err : AppTheme.pri).opacity(0.45), radius: 8, y: 3)
                    .scaleEffect(vm.pttRecording ? 1.12 : 1.0)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                if !vm.pttRecording {
                                    vm.startPttTalk()
                                }
                            }
                            .onEnded { _ in
                                vm.stopPttTalkAndSend()
                            }
                    )
            }
        }
        .padding(.trailing, 14)
        .padding(.bottom, 86)
    }
}

struct PttSettingsSheet: View {
    @EnvironmentObject var vm: ParkingViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Toggle("Tắt loa nhận bộ đàm", isOn: Binding(
                    get: { vm.config.pttMuted },
                    set: {
                        vm.config.pttMuted = $0
                        vm.saveConfig()
                    }
                ))
                Section("Chọn người nhận") {
                    Button {
                        vm.pttTargetId = "ALL"
                        vm.pttTargetLabel = "Cả nhóm"
                        dismiss()
                    } label: {
                        HStack {
                            Text("📢 Cả nhóm")
                            Spacer()
                            if vm.pttTargetId == "ALL" { Image(systemName: "checkmark").foregroundColor(AppTheme.ok) }
                        }
                    }
                    ForEach(vm.stations) { st in
                        Button {
                            vm.pttTargetId = st.stationId
                            vm.pttTargetLabel = st.deviceName
                            dismiss()
                        } label: {
                            HStack {
                                Text("👤 \(st.deviceName) (\(st.stationId))")
                                Spacer()
                                if vm.pttTargetId == st.stationId { Image(systemName: "checkmark").foregroundColor(AppTheme.ok) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Bộ đàm nhóm (PTT)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
        }
    }
}
