import SwiftUI

struct MemberLoginSheet: View {
    @EnvironmentObject var vm: ParkingViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var selectedMember: MemberOption? = nil
    @State private var manualName: String = ""
    @State private var birthDate: String = ""
    @State private var phone: String = ""
    @State private var errorMsg: String = ""
    @State private var submitting: Bool = false

    private var dark: Bool { vm.config.darkTheme }

    private var filteredMembers: [MemberOption] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return vm.members }
        return vm.members.filter { $0.fullName.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Text("Chọn họ tên người trực để đóng dấu trách nhiệm lên ảnh và đồng bộ cấu hình camera.")
                        .font(.system(size: 13))
                        .foregroundColor(AppTheme.muted(dark))
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !vm.members.isEmpty {
                        SurfaceCard(dark: dark) {
                            TextField("Tìm họ tên thành viên...", text: $searchText)
                                .padding(10)
                                .background(AppTheme.sub(dark))
                                .clipShape(RoundedRectangle(cornerRadius: 10))

                            ScrollView {
                                LazyVStack(spacing: 6) {
                                    ForEach(filteredMembers.prefix(40)) { m in
                                        let isSel = selectedMember?.id == m.id
                                        Button {
                                            selectedMember = m
                                            manualName = m.fullName
                                            errorMsg = ""
                                        } label: {
                                            HStack {
                                                Text(m.fullName)
                                                    .font(.system(size: 14, weight: isSel ? .bold : .medium))
                                                    .foregroundColor(isSel ? AppTheme.shopee : AppTheme.text(dark))
                                                Spacer()
                                                if isSel {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .foregroundColor(AppTheme.shopee)
                                                }
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .background(isSel ? AppTheme.shopee.opacity(0.14) : AppTheme.sub(dark))
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .frame(maxHeight: 200)
                        }
                    } else {
                        SurfaceCard(dark: dark) {
                            Text("Nhập họ tên thật (VD: Minh Quang)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(AppTheme.muted(dark))
                            TextField("Họ và tên...", text: $manualName)
                                .padding(10)
                                .background(AppTheme.sub(dark))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            Button("🔄 Tải danh sách thành viên") {
                                Task { await vm.fetchMembersList() }
                            }
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(AppTheme.priLight)
                        }
                    }

                    if vm.priceConfig.requireMemberLogin {
                        SurfaceCard(dark: dark) {
                            Text("Xác thực ca trực")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(AppTheme.text(dark))
                            TextField("Ngày sinh (DD/MM/YYYY hoặc YYYY-MM-DD)", text: $birthDate)
                                .keyboardType(.numbersAndPunctuation)
                                .padding(10)
                                .background(AppTheme.sub(dark))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            TextField("Số điện thoại", text: $phone)
                                .keyboardType(.phonePad)
                                .padding(10)
                                .background(AppTheme.sub(dark))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }

                    if !errorMsg.isEmpty {
                        Text(errorMsg)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(AppTheme.err)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        submitLogin()
                    } label: {
                        HStack {
                            if submitting { ProgressView().tint(.white) }
                            Text(submitting ? "Đang xác thực..." : "Xác nhận vào ca")
                                .font(.system(size: 15, weight: .heavy))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(AppTheme.shopeeGradient)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(submitting)
                }
                .padding()
            }
            .background(AppTheme.bg(dark).ignoresSafeArea())
            .navigationTitle("Đăng nhập ca trực")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if vm.config.operatorConfirmed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Đóng") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(!vm.config.operatorConfirmed)
    }

    private func submitLogin() {
        errorMsg = ""
        let targetName = (selectedMember?.fullName ?? manualName).trimmingCharacters(in: .whitespacesAndNewlines)
        let (okName, cleanOrErr) = OperatorNamePolicy.validateOperatorName(targetName, stationId: vm.config.stationId)
        if !okName {
            errorMsg = cleanOrErr
            return
        }
        if let m = selectedMember {
            submitting = true
            Task {
                let (ok, msg) = await vm.verifyAndLoginMember(member: m, birthDate: birthDate, phone: phone)
                submitting = false
                if ok {
                    dismiss()
                } else {
                    errorMsg = msg
                }
            }
        } else if !vm.priceConfig.requireMemberLogin {
            vm.config.deviceName = cleanOrErr
            vm.config.operatorConfirmed = true
            vm.saveConfig()
            vm.showMemberLogin = false
            dismiss()
        } else {
            errorMsg = "Vui lòng chọn tên trong danh sách thành viên để xác thực!"
        }
    }
}
