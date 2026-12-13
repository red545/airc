// Copyright 2026 Mantra Patel
// SPDX-License-Identifier: Apache-2.0
// Modified by The Airc Authors

#include "ui/base/mojom/window_open_disposition.mojom-shared.h"
#include "airc/core/airc_browser.h"

#import <AppKit/AppKit.h>

#include "base/auto_reset.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "chrome/browser/ui/browser_window/public/global_browser_collection.h"
#include "chrome/browser/ui/unload_controller.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/web_contents.h"
#include "airc/core/airc_browser_window.h"
#include "airc/core/airc_contents_background.h"
#include "airc/core/airc_desktop_capture.h"
#include "airc/core/airc_fake_media.h"
#include "airc/core/airc_app_urls.h"
#include "airc/core/airc_page_channel.h"
#import "airc/core/airc_internal.h"
#import "airc/core/airc_api_internal.h"
#include "ui/gfx/geometry/rect.h"
#include "url/url_constants.h"

namespace airc {

AircWebContentsDelegate::AircWebContentsDelegate(
    BrowserWindowInterface* browser,
    ExclusiveAccessManager& exclusive_access_manager,
    chrome::BrowserCommandController& command_controller,
    UnloadController& unload_controller,
    web_app::AppBrowserController* app_browser_controller,
    BrowserWindow& window,
    DesktopBrowserWindowCapabilities& capabilities,
    BrowserUiController& browser_ui_controller,
    base::WeakPtr<WindowHost> host)
    : BrowserWebContentsDelegate(browser,
                                 exclusive_access_manager,
                                 command_controller,
                                 unload_controller,
                                 app_browser_controller,
                                 window,
                                 capabilities,
                                 browser_ui_controller),
      host_(std::move(host)),
      ours_(browser) {}

AircWebContentsDelegate::~AircWebContentsDelegate() {
  AircBrowserWindow::Forget(ours_);
}

namespace {
bool RouteLink(content::WebContents* source, const GURL& url,
               ui::mojom::WindowOpenDisposition disposition, bool gesture) {
  if (!url.SchemeIsHTTPOrHTTPS()) return false;
  id<AircEngineDelegate> delegate = airc::g_delegate;
  if (![delegate respondsToSelector:@selector(engine:routeLink:opener:)]) return false;
  return [delegate engine:AircEngine.sharedEngine
      routeLink:@{@"url":base::SysUTF8ToNSString(url.spec()), @"source":@"page",
                  @"disposition":@(DispositionName(disposition)), @"userGesture":@(gesture)}
      opener:source ? TabBridge::GetOrCreate(source)->tab() : nil];
}
bool IsWindowDisposition(ui::mojom::WindowOpenDisposition d) {
  return d == ui::mojom::WindowOpenDisposition::kNewPopup ||
         d == ui::mojom::WindowOpenDisposition::kNewWindow;
}
bool IsNewTabDisposition(ui::mojom::WindowOpenDisposition d) {
  return IsWindowDisposition(d) ||
         d == ui::mojom::WindowOpenDisposition::kNewForegroundTab ||
         d == ui::mojom::WindowOpenDisposition::kNewBackgroundTab ||
         d == ui::mojom::WindowOpenDisposition::kNewSplitView;
}
}

content::WebContents* AircWebContentsDelegate::OpenURLFromTab(
    content::WebContents* source,
    const content::OpenURLParams& params,
    base::OnceCallback<void(content::NavigationHandle&)>
        navigation_handle_callback) {
  if (source && params.url.SchemeIs(url::kJavaScriptScheme)) {
    EndAheadBlank(source);
  }
  if (InterceptAppURL(source, params.url, params.user_gesture)) {
    return nullptr;
  }
  if (params.disposition != ui::mojom::WindowOpenDisposition::kCurrentTab &&
      RouteLink(source, params.url, params.disposition, params.user_gesture)) return nullptr;
  WindowHost* host = host_.get();
  if (!host || !IsNewTabDisposition(params.disposition)) {
    return BrowserWebContentsDelegate::OpenURLFromTab(
        source, params, std::move(navigation_handle_callback));
  }
  content::OpenURLParams tab_params(params);
  auto pending = host->ScopedPendingOpen(
      {params.disposition, source ? source->GetWeakPtr() : nullptr});
  if (IsWindowDisposition(params.disposition)) {
    tab_params.disposition = ui::mojom::WindowOpenDisposition::kNewForegroundTab;
  } else if (params.disposition == ui::mojom::WindowOpenDisposition::kNewSplitView) {
    tab_params.disposition = ui::mojom::WindowOpenDisposition::kNewBackgroundTab;
  }
  return BrowserWebContentsDelegate::OpenURLFromTab(
      source, tab_params, std::move(navigation_handle_callback));
}

content::WebContents* AircWebContentsDelegate::AddNewContents(
    content::WebContents* source,
    std::unique_ptr<content::WebContents> new_contents,
    const GURL& target_url,
    ui::mojom::WindowOpenDisposition disposition,
    const blink::mojom::WindowFeatures& window_features,
    bool user_gesture,
    bool* was_blocked) {
  if (InterceptAppURL(source, target_url, user_gesture)) {
    return nullptr;
  }
  if (RouteLink(source, target_url, disposition, user_gesture)) {
    if (was_blocked) *was_blocked = true;
    return nullptr;
  }
  if (host_ && new_contents) {
    TabBridge* bridge = TabBridge::GetOrCreate(new_contents.get());
    bridge->set_open({disposition, source ? source->GetWeakPtr() : nullptr});
    if (disposition == ui::mojom::WindowOpenDisposition::kNewPopup) {
      NSMutableDictionary* features = [NSMutableDictionary dictionary];
      const gfx::Rect& bounds = window_features.bounds;
      if (window_features.has_x) {
        features[@"x"] = @(bounds.x());
      }
      if (window_features.has_y) {
        features[@"y"] = @(bounds.y());
      }
      if (window_features.has_width) {
        features[@"width"] = @(bounds.width());
      }
      if (window_features.has_height) {
        features[@"height"] = @(bounds.height());
      }
      bridge->set_popup_features(features);
    }
    if (IsWindowDisposition(disposition)) {
      disposition = ui::mojom::WindowOpenDisposition::kNewForegroundTab;
    }
  }
  return BrowserWebContentsDelegate::AddNewContents(
      source, std::move(new_contents), target_url, disposition,
      window_features, user_gesture, was_blocked);
}

void AircWebContentsDelegate::UpdateTargetURL(content::WebContents* source,
                                            const GURL& url) {
  BrowserWebContentsDelegate::UpdateTargetURL(source, url);
  AircTab* tab = TabBridge::GetOrCreate(source)->tab();
  id<AircTabDelegate> delegate = tab.delegate;
  if ([delegate respondsToSelector:@selector(tab:didChangeStatusText:)]) {
    [delegate tab:tab didChangeStatusText:base::SysUTF8ToNSString(url.spec())];
  }
}

void AircWebContentsDelegate::RequestMediaAccessPermission(
    content::WebContents* web_contents,
    const content::MediaStreamRequest& request,
    content::MediaResponseCallback callback) {
  content::MediaStreamRequest granted(request);
  ApplyDesktopCaptureGrant(web_contents, granted);
  KeepAudioCaptureFake(granted);
  BrowserWebContentsDelegate::RequestMediaAccessPermission(web_contents, granted,
                                                           std::move(callback));
}

void AircWebContentsDelegate::ActivateContents(content::WebContents* contents) {
  AircTab* tab = TabBridge::GetOrCreate(contents)->tab();
  id<AircTabDelegate> delegate = tab.delegate;
  if (![delegate respondsToSelector:@selector(tab:requestsActivation:)]) {
    BrowserWebContentsDelegate::ActivateContents(contents);
    return;
  }
  const bool pip =
      PictureInPictureWindowManager::GetInstance()->GetWebContents() == contents;
  [delegate tab:tab requestsActivation:pip ? @"pictureInPicture" : @"page"];
}

void AircWebContentsDelegate::RendererUnresponsive(
    content::WebContents* source,
    content::RenderWidgetHost* render_widget_host,
    base::RepeatingClosure hang_monitor_restarter) {
  TabBridge::GetOrCreate(source)->SetUnresponsive(
      render_widget_host, std::move(hang_monitor_restarter));
}

void AircWebContentsDelegate::RendererResponsive(
    content::WebContents* source,
    content::RenderWidgetHost* render_widget_host) {
  TabBridge::GetOrCreate(source)->SetResponsive(render_widget_host);
}

void AircWebContentsDelegate::CloseContents(content::WebContents* source) {
  TabBridge* bridge = source ? TabBridge::FromWebContents(source) : nullptr;
  if (!bridge || !bridge->closing_after_unload()) {
    BrowserWebContentsDelegate::CloseContents(source);
    return;
  }
  BrowserWindowInterface* browser =
      GlobalBrowserCollection::GetInstance()->FindBrowserWithTab(source);
  if (!browser) {
    return;
  }
  auto* unload = UnloadController::From(browser);
  if (unload->is_attempting_to_close_browser()) {
    // M160 moved the unload-state transition out of CanCloseContents and into
    // CloseContents. Let it advance a window/shutdown close; it may destroy
    // the source and delegate synchronously, so do not touch either afterwards.
    BrowserWebContentsDelegate::CloseContents(source);
    return;
  }
  if (unload->CanCloseContents(source)) {
    DeleteTabClosedByHost(source);
  }
}

}
