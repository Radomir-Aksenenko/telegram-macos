import Foundation
import PlatformServices

public protocol WindowsDisplaySource: DesktopDisplaySource where Monitor == WindowsMonitor {}
public typealias WindowsScreens = PlatformScreensStore<WindowsDisplayLayout>
