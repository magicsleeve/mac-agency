// macAgency 메뉴 막대 앱.
//
// 화면만 그린다. 무엇을 보여줄지는 MacAgencyCore의 MenuState.build가 JSON으로 정하고,
// 버튼은 MacAgencyCore(Pending.respond 등)를 부른다. 키체인에 접근하지 않는다.
// 훅·상태표시줄 명령은 이 앱의 허브(Hub, 소켓)로 요청·사용량을 보낸다. 알림도 이 앱이 띄운다(Notifications).
// 앱이 꺼져 있으면 macAgency는 관여하지 않는다. 허브가 바뀌었다고 알리면 즉시, 메뉴가 열려 있는 동안엔 30초마다 다시 읽는다.
import AppKit
import MacAgencyCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { BundleSetup.offerSetup() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appHub?.stop()  // 기다리던 훅은 연결이 끊긴 것을 보고 결정 없이 끝난다
    }
}

/// 이 앱의 허브 (훅·명령과 소켓으로 통신). 설치 창만 띄우는 내려받은 앱·화면 확인용 실행에서는 nil
nonisolated(unsafe) var appHub: Hub?

struct MacAgencyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()

    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
        makeIconIfRequested()
        snapshotIfRequested(store)
    }

    var body: some Scene {
        MenuBarExtra {
            ContentView().environmentObject(store)
        } label: {
            MenuLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
