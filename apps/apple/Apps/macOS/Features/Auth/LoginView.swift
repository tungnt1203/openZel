import AppKit
import OpenZelKit
import SwiftUI

struct LoginView: View {
    @Bindable var model: AppModel
    @State private var registering = false
    @State private var phone = ""
    @State private var password = ""
    @State private var name = ""
    @State private var showingPassword = false

    private var ready: Bool {
        !model.busy && !phone.isEmpty && !password.isEmpty
            && (!registering || password.count >= 8 && !name.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 44)).foregroundStyle(Theme.accent)
            Text("openZel").font(.largeTitle.bold()).foregroundStyle(Theme.accent)
            Text(registering ? "Tạo tài khoản mới" : "Đăng nhập để nhắn tin mã hoá đầu cuối")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 10) {
                field("phone") { TextField("Số điện thoại", text: $phone) }
                field("lock") {
                    HStack {
                        if showingPassword {
                            TextField("Mật khẩu", text: $password)
                        } else {
                            SecureField("Mật khẩu", text: $password)
                        }
                        Button { showingPassword.toggle() } label: {
                            Image(systemName: showingPassword ? "eye.slash" : "eye").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showingPassword ? "Ẩn mật khẩu" : "Hiện mật khẩu")
                    }
                }
                if registering {
                    field("person") { TextField("Tên hiển thị", text: $name) }
                    Text("Số bắt đầu bằng 0 được hiểu là số Việt Nam. Mật khẩu từ 8 ký tự.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
            if let error = model.error { Text(error).font(.callout).foregroundStyle(.red) }
            if model.atDeviceLimit {
                Button("Gỡ thiết bị cũ nhất và đăng nhập") {
                    model.login(phone: phone, password: password, name: nil, replaceOldest: true)
                }
            }
            Button {
                model.login(phone: phone, password: password, name: registering ? name : nil)
            } label: {
                HStack(spacing: 8) {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text(registering ? "Đăng ký" : "Đăng nhập").bold()
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Theme.accent)
            .keyboardShortcut(.defaultAction)
            .disabled(!ready)
            Button(registering ? "Đã có tài khoản" : "Tạo tài khoản") {
                registering.toggle()
                model.error = nil
            }
                .buttonStyle(.link)
        }
        .padding(32)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel).shadow(color: .black.opacity(0.08), radius: 16, y: 6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }

    private func field(_ icon: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            content().textFieldStyle(.plain)
        }
        .padding(10)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
    }
}
