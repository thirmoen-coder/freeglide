import FreeglideCore
import FreeglideUI

@MainActor func checkApp(_ suite: CheckSuite) async {
    await suite.check("Norwegian explanation when Apple Intelligence is off") {
        try expect(AppStrings.explanation(.disabled).contains("slått av"))
        try expect(AppStrings.explanation(.disabled) != AppStrings.explanation(.available))
        try expect(AppStrings.explanation(.notReady) != AppStrings.explanation(.unsupported))
        let services = AppServices.live()
        _ = MenuContent(services: services)
        try expect(await FakePermissions().status(.microphone) == .denied)
    }
    await checkSession(suite)
    await checkApproval(suite)
    await checkSetup(suite)
    await checkLibrary(suite)
    await checkGeometry(suite)
    await checkPromises(suite)
    await checkPictures(suite)
    await checkFeedback(suite)
}
