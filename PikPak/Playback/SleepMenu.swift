import SwiftUI

struct SleepMenu: View {
    let selected: SleepMode?
    let choose: (SleepMode?) -> Void

    var body: some View {
        Menu {
            ForEach(SleepMode.allCases) { option in
                Button { choose(option) } label: {
                    if selected == option { Label(option.label, systemImage: "checkmark") }
                    else { Text(option.label) }
                }
            }
            if selected != nil {
                Divider()
                Button("取消定时暂停", role: .destructive) { choose(nil) }
            }
        } label: {
            #if arch(wasm32)
            Text(selected?.label ?? L("定时暂停"))
            #else
            Label(selected?.label ?? L("定时暂停"), systemImage: "moon.zzz")
            #endif
        }
    }
}
