// Copyright 2026 Mantra Patel
// SPDX-License-Identifier: Apache-2.0
// Modified by The Airc Authors

#include "airc/core/airc_context_menu.h"

#import <AppKit/AppKit.h>
#include <os/log.h>

#include <optional>
#include <string>
#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "chrome/browser/renderer_context_menu/render_view_context_menu.h"
#include "chrome/browser/ui/cocoa/renderer_context_menu/render_view_context_menu_mac_cocoa.h"
#import "components/remote_cocoa/app_shim/menu_controller_cocoa_delegate_impl.h"
#include "ui/base/cocoa/menu_utils.h"
#import "ui/menus/cocoa/menu_controller.h"
#include "ui/views/controls/menu/menu_controller_cocoa_delegate_params.h"
#include "ui/views/interaction/element_tracker_views.h"
#include "ui/views/widget/widget.h"
#include "chrome/browser/ui/tab_contents/chrome_web_contents_menu_helper.h"
#include "chrome/browser/devtools/devtools_window.h"
#include "chrome/browser/ui/tab_contents/chrome_web_contents_view_delegate.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/browser_context.h"
#include "ui/base/clipboard/clipboard.h"
#include "ui/base/clipboard/clipboard_format_type.h"
#include "ui/base/data_transfer_policy/data_transfer_endpoint.h"
#include "chrome/browser/ui/views/tab_contents/chrome_web_contents_view_delegate_views_mac.h"
#include "chrome/app/chrome_command_ids.h"
#include "chrome/grit/generated_resources.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "content/public/common/drop_data.h"
#include "airc/core/airc_browser.h"
#include "airc/core/airc_context_menu_share.h"
#include "airc/core/airc_extension_drop.h"
#include "airc/core/airc_launch_switches.h"
#import "airc/core/airc_page_view.h"
#import "airc/core/airc_internal.h"
#include "ui/events/event_constants.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/mojom/window_open_disposition.mojom-shared.h"

namespace airc {

namespace {

constexpr int kHostFirst = IDC_CONTENT_CONTEXT_CUSTOM_FIRST + 900;
constexpr int kHostLast = IDC_CONTENT_CONTEXT_CUSTOM_FIRST + 999;
constexpr int kShareFirst = IDC_CONTENT_CONTEXT_CUSTOM_FIRST + 890;
constexpr int kShareLast = IDC_CONTENT_CONTEXT_CUSTOM_FIRST + 899;
constexpr int kOpenLinkInProfileItems = 100;

AircTab* TabOf(content::WebContents* contents) {
  return WindowHost::ForContents(contents) ? TabBridge::GetOrCreate(contents)->tab() : nil;
}

// A DevTools frontend docked in an Airc window: no tab of a Browser, but its
// view is in the inspected page's window (the app hosts it next to the page).
// Chrome's menu would look for a views widget there and drop every menu.
WindowHost* DockedFrontendHost(content::WebContents* contents) {
  if (!contents || TabOf(contents) || !DevToolsWindow::IsDevToolsWindow(contents)) {
    return nullptr;
  }
  NSView* view = contents->GetNativeView().GetNativeNSView();
  return view.window ? WindowHost::ForNSWindow(view.window) : nullptr;
}

NSArray* DescribeMenu(ui::MenuModel* model) {
  NSMutableArray* items = [NSMutableArray array];
  for (size_t i = 0; model && i < model->GetItemCount(); ++i) {
    const ui::MenuModel::ItemType type = model->GetTypeAt(i);
    NSMutableDictionary* item = [@{
      @"id" : @(model->GetCommandIdAt(i)),
      @"label" : base::SysUTF16ToNSString(model->GetLabelAt(i)),
      @"enabled" : @(model->IsEnabledAt(i)),
      @"visible" : @(model->IsVisibleAt(i)),
      @"separator" : @(type == ui::MenuModel::TYPE_SEPARATOR),
      @"type" : @(static_cast<int>(type)),
    } mutableCopy];
    if (type == ui::MenuModel::TYPE_SUBMENU ||
        type == ui::MenuModel::TYPE_ACTIONABLE_SUBMENU) {
      item[@"submenu"] = DescribeMenu(model->GetSubmenuModelAt(i));
    }
    [items addObject:item];
  }
  return items;
}

bool FindPicked(ui::MenuModel* model,
                NSArray* path,
                int command,
                ui::MenuModel** owner,
                size_t* index) {
  if (path) {
    for (NSUInteger depth = 0; model && depth < path.count; ++depth) {
      NSNumber* step = [path[depth] isKindOfClass:NSNumber.class] ? path[depth] : nil;
      if (!step || step.longLongValue < 0 ||
          static_cast<size_t>(step.longLongValue) >= model->GetItemCount()) {
        return false;
      }
      const size_t i = static_cast<size_t>(step.longLongValue);
      if (depth + 1 == path.count) {
        if (model->GetCommandIdAt(i) != command) {
          return false;
        }
        *owner = model;
        *index = i;
        return true;
      }
      model = model->GetSubmenuModelAt(i);
    }
    return false;
  }
  for (size_t i = 0; model && i < model->GetItemCount(); ++i) {
    if (model->GetCommandIdAt(i) == command) {
      *owner = model;
      *index = i;
      return true;
    }
    if (FindPicked(model->GetSubmenuModelAt(i), nil, command, owner, index)) {
      return true;
    }
  }
  return false;
}

class AircContextMenu : public RenderViewContextMenuMacCocoa {
 public:
  AircContextMenu(content::RenderFrameHost& render_frame_host,
                  const content::ContextMenuParams& params,
                  bool is_paste_enabled,
                  bool is_paste_and_match_style_enabled,
                  NSView* parent_view)
      : RenderViewContextMenuMacCocoa(render_frame_host, params, is_paste_enabled,
                                      is_paste_and_match_style_enabled, parent_view),
        parent_view_(parent_view) {}

  ~AircContextMenu() override { [menu_controller_ cancel]; }

  void Show() override {
    if (!ShowThroughHost()) {
      ShowNative();
    }
  }

  // RenderViewContextMenuMacCocoa::Show(), with the widget looked up through
  // the page's WindowHost. Pages live in the app's own NSWindow (embedded
  // WindowHost), which is no views widget, so Chromium's
  // GetTopLevelWidgetForNativeView() finds nothing there and drops every
  // native context menu: right-click and Control-click alike.
  void ShowNative() {
    content::WebContents* contents = source_web_contents_;
    views::Widget* widget =
        views::Widget::GetTopLevelWidgetForNativeView(contents->GetNativeView());
    if (!widget) {
      WindowHost* host = WindowHost::ForContents(contents);
      if (!host) host = DockedFrontendHost(contents);
      widget = host ? host->widget() : nullptr;
    }
    NSView* parent = parent_view_;
    if (!widget || !parent.window) {
      return;
    }
    menu_controller_delegate_ = [[MenuControllerCocoaDelegateImpl alloc]
        initWithParams:views::MenuControllerParamsForWidget(widget)];
    menu_controller_ =
        [[MenuControllerCocoa alloc] initWithModel:&menu_model_
                                     isContextMenu:YES
                                          delegate:menu_controller_delegate_];
    NSPoint position = NSMakePoint(params().x, NSHeight(parent.bounds) - params().y);
    position = [parent convertPoint:position toView:nil];
    NSEvent* click =
        ui::EventForPositioningContextMenuRelativeToWindow(position, parent.window);
    ui::ShowContextMenu(menu_controller_.menu, click, parent,
                        /*allow_nested_tasks=*/true,
                        views::ElementTrackerViews::GetContextForWidget(widget));
  }

  // The base class's own menu controller stays nil: these act on ours.
  void CancelToolkitMenu() override { [menu_controller_ cancel]; }
  void UpdateToolkitMenuItem(int command_id,
                             bool enabled,
                             bool hidden,
                             const std::u16string& title) override {
    NSMenuItem* item = MenuItemByID(&menu_model_, [menu_controller_ menu], command_id);
    if (!item) return;
    item.enabled = enabled;
    item.title = base::SysUTF16ToNSString(title);
    item.hidden = hidden;
  }

  void ArrangeLikeDia() {
    AircTab* tab = TabOf(source_web_contents_);
    if (params().link_url.is_valid() &&
        [tab.delegate respondsToSelector:@selector(tab:spacesForContextMenuLink:)] &&
        [tab.delegate respondsToSelector:@selector(tab:openContextMenuLink:inSpace:)]) {
      NSArray* spaces = [tab.delegate tab:tab spacesForContextMenuLink:base::SysUTF8ToNSString(params().link_url.spec())];
      space_menu_ = std::make_unique<ui::SimpleMenuModel>(this);
      for (NSDictionary* space in spaces) {
        if (space_ids_.size() == 100) break;
        if (![space[@"id"] isKindOfClass:NSString.class] || ![space[@"title"] isKindOfClass:NSString.class]) continue;
        space_menu_->AddItem(kHostLast + 2 + space_ids_.size(), base::SysNSStringToUTF16(space[@"title"]));
        space_ids_.push_back(base::SysNSStringToUTF8(space[@"id"]));
      }
      if (!space_ids_.empty()) menu_model_.AddSubMenu(kHostLast + 1, u"Open link in Space", space_menu_.get());
    }
    for (size_t i = menu_model_.GetItemCount(); i-- > 0;) {
      const int command = menu_model_.GetCommandIdAt(i);
      if (command == IDC_CONTENT_CONTEXT_OPENLINKINPROFILE ||
          (command >= IDC_OPEN_LINK_IN_PROFILE_FIRST &&
           command < IDC_OPEN_LINK_IN_PROFILE_FIRST + kOpenLinkInProfileItems)) {
        menu_model_.RemoveItemAt(i);
      }
    }
    const std::optional<size_t> save =
        menu_model_.GetIndexOfCommandId(IDC_CONTENT_CONTEXT_SAVELINKAS);
    const std::optional<size_t> copy =
        menu_model_.GetIndexOfCommandId(IDC_CONTENT_CONTEXT_COPYLINKLOCATION);
    if (save && copy && *save > *copy) {
      menu_model_.RemoveItemAt(*save);
      menu_model_.InsertItemWithStringIdAt(*copy, IDC_CONTENT_CONTEXT_SAVELINKAS,
                                           IDS_CONTENT_CONTEXT_SAVELINKAS);
    }
    const std::optional<size_t> reload = menu_model_.GetIndexOfCommandId(IDC_RELOAD);
    if (!reload) {
      return;
    }
    if (!menu_model_.GetIndexOfCommandId(IDC_BACK)) {
      menu_model_.InsertItemWithStringIdAt(
          menu_model_.GetIndexOfCommandId(IDC_FORWARD).value_or(*reload), IDC_BACK,
          IDS_CONTENT_CONTEXT_BACK);
    }
    if (!menu_model_.GetIndexOfCommandId(IDC_FORWARD)) {
      menu_model_.InsertItemWithStringIdAt(*menu_model_.GetIndexOfCommandId(IDC_BACK) + 1,
                                           IDC_FORWARD, IDS_CONTENT_CONTEXT_FORWARD);
    }
  }

  void RemoveViewlessItems() {
    for (int command : {IDC_CONTENT_CONTEXT_OPEN_IN_READING_MODE,
                        IDC_CONTENT_CONTEXT_LISTEN_TO_THIS_PAGE,
                        IDC_CONTENT_CONTEXT_TRANSLATE,
                        IDC_CONTENT_CONTEXT_PARTIAL_TRANSLATE,
                        IDC_CONTENT_CONTEXT_GENERATE_QR_CODE, IDC_SEND_TAB_TO_SELF,
                        IDC_CONTENT_CONTEXT_SEARCHLENSFORIMAGE,
                        IDC_CONTENT_CONTEXT_SEARCHLENSFORVIDEOFRAME,
                        IDC_CONTENT_CONTEXT_LENS_REGION_SEARCH}) {
      while (std::optional<size_t> index = menu_model_.GetIndexOfCommandId(command)) {
        menu_model_.RemoveItemAt(*index);
      }
    }
    const auto separator = [this](size_t i) {
      return menu_model_.GetTypeAt(i) == ui::MenuModel::TYPE_SEPARATOR;
    };
    for (size_t i = menu_model_.GetItemCount(); i-- > 0;) {
      const size_t count = menu_model_.GetItemCount();
      if (i < count && separator(i) &&
          (i == 0 || i + 1 == count || separator(i + 1))) {
        menu_model_.RemoveItemAt(i);
      }
    }
  }

  void AddHostItems() {
    const std::u16string& selection = params().selection_text;
    AircTab* tab = TabOf(source_web_contents_);
    id<AircTabDelegate> delegate = tab.delegate;
    NSMutableArray<NSDictionary*>* items = [NSMutableArray array];
    if (!selection.empty() && !params().is_editable &&
        [delegate respondsToSelector:@selector(tab:contextMenuItemsForSelection:)]) {
      [items addObjectsFromArray:[delegate tab:tab
          contextMenuItemsForSelection:base::SysUTF16ToNSString(selection)] ?: @[]];
    }
    if ([delegate respondsToSelector:@selector(tab:contextMenuItemsForPage:)]) {
      [items addObjectsFromArray:[delegate tab:tab contextMenuItemsForPage:@{
        @"linkURL": base::SysUTF8ToNSString(params().link_url.spec()),
        @"mediaType": @(static_cast<int>(params().media_type)),
        @"selection": base::SysUTF16ToNSString(selection),
        @"editable": @(params().is_editable)
      }] ?: @[]];
    }
    std::optional<size_t> copy =
        menu_model_.GetIndexOfCommandId(IDC_CONTENT_CONTEXT_COPY);
    size_t at = copy ? *copy + 1 : menu_model_.GetItemCount();
    for (NSDictionary* item in items) {
      NSString* item_id = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : nil;
      NSString* title = [item[@"title"] isKindOfClass:NSString.class] ? item[@"title"] : nil;
      const int command = kHostFirst + static_cast<int>(host_items_.size());
      if (!item_id || !title || command > kHostLast) {
        continue;
      }
      host_items_.push_back(base::SysNSStringToUTF8(item_id));
      size_t place = at;
      bool replaced = false;
      if ([item[@"replaces"] isEqual:@"search"]) {
        for (int chrome_id : {IDC_CONTENT_CONTEXT_SEARCHWEBFOR,
                              IDC_CONTENT_CONTEXT_SEARCHWEBFORNEWTAB}) {
          if (std::optional<size_t> index = menu_model_.GetIndexOfCommandId(chrome_id)) {
            if (!replaced) {
              place = *index;
            }
            menu_model_.RemoveItemAt(*index);
            replaced = true;
            if (*index < at) {
              --at;
            }
          }
        }
      }
      menu_model_.InsertItemAt(place, command, base::SysNSStringToUTF16(title));
      if (!replaced || place < at) {
        ++at;
      }
    }
  }

  void AddShareItems() {
    AircTab* tab = TabOf(source_web_contents_);
    if (![tab.delegate respondsToSelector:@selector(tab:shareFromContextMenu:)]) {
      return;
    }
    shares_ = ContextMenuSharesFor(params());
    for (size_t i = 0; i < shares_.size(); ++i) {
      size_t at = menu_model_.GetItemCount();
      for (int neighbour : ContextMenuShareNeighbours(shares_[i])) {
        if (std::optional<size_t> index = menu_model_.GetIndexOfCommandId(neighbour)) {
          at = *index + 1;
          while (at < menu_model_.GetItemCount() &&
                 menu_model_.GetTypeAt(at) != ui::MenuModel::TYPE_SEPARATOR) {
            ++at;
          }
          break;
        }
      }
      menu_model_.InsertItemAt(at, kShareFirst + static_cast<int>(i),
                               ContextMenuShareTitle(shares_[i], shares_.size() == 1));
    }
  }

 protected:
  bool IsCommandIdEnabled(int command_id) const override {
    if (command_id > kHostLast && command_id <= kHostLast + 101) return true;
    if (command_id >= kHostFirst && command_id <= kHostLast) {
      return true;
    }
    if (command_id >= kShareFirst && command_id <= kShareLast) {
      return true;
    }
    return RenderViewContextMenuMacCocoa::IsCommandIdEnabled(command_id);
  }

  void ExecuteCommand(int command_id, int event_flags) override {
    if (command_id >= kHostLast + 2 && command_id < kHostLast + 2 + static_cast<int>(space_ids_.size())) {
      AircTab* tab = TabOf(source_web_contents_);
      if ([tab.delegate respondsToSelector:@selector(tab:openContextMenuLink:inSpace:)]) {
        [tab.delegate tab:tab openContextMenuLink:base::SysUTF8ToNSString(params().link_url.spec())
                 inSpace:base::SysUTF8ToNSString(space_ids_[command_id - kHostLast - 2])];
      }
      return;
    }
    if (command_id == IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW && TabOf(source_web_contents_)) {
      OpenURLWithExtraHeaders(params_.link_url, params_.frame_url, params_.frame_origin,
                              ui::mojom::WindowOpenDisposition::kNewSplitView, ui::PAGE_TRANSITION_LINK,
                              std::string(), true, base::DoNothing());
      return;
    }
    if (command_id >= kShareFirst && command_id <= kShareLast) {
      const size_t share = command_id - kShareFirst;
      if (share < shares_.size() && GetRenderFrameHost()) {
        ShareFromContextMenu(*GetRenderFrameHost(), params(), shares_[share]);
      }
      return;
    }
    const size_t index = command_id - kHostFirst;
    if (command_id < kHostFirst || command_id > kHostLast ||
        index >= host_items_.size()) {
      RenderViewContextMenuMacCocoa::ExecuteCommand(command_id, event_flags);
      return;
    }
    AircTab* tab = TabOf(source_web_contents_);
    id<AircTabDelegate> delegate = tab.delegate;
    if ([delegate respondsToSelector:@selector(tab:contextMenuCommand:text:modifiers:)]) {
      [delegate tab:tab
          contextMenuCommand:base::SysUTF8ToNSString(host_items_[index])
                        text:base::SysUTF16ToNSString(params().selection_text)
                   modifiers:@{
                     @"metaKey" : @((event_flags & ui::EF_COMMAND_DOWN) != 0),
                     @"shiftKey" : @((event_flags & ui::EF_SHIFT_DOWN) != 0),
                     @"altKey" : @((event_flags & ui::EF_ALT_DOWN) != 0),
                   }];
    }
  }

 private:
  bool ShowThroughHost() {
    static const bool to_host = BackgroundInstance() || TestFlag("contextMenu");
    if (!to_host) {
      return false;
    }
    AircTab* tab = TabOf(GetWebContents());
    id<AircTabDelegate> delegate = tab.delegate;
    const bool runs = [delegate respondsToSelector:@selector(tab:runContextMenu:)];
    if (!runs && ![delegate respondsToSelector:@selector(tab:didShowContextMenu:)]) {
      return false;
    }
    base::WeakPtr<AircContextMenu> weak = weak_factory_.GetWeakPtr();
    ui::SimpleMenuModel* model = &menu_model_;
    // The host bypasses Cocoa's menu runner, which normally pairs these calls.
    // MenuClosed without OnMenuWillShow trips WebContents' showing-menu DCHECK.
    OnMenuWillShow(model);
    if (!weak) return true;
    NSNumber* command = nil;
    NSNumber* flags = nil;
    NSArray* path = nil;
    if (runs) {
      NSDictionary* picked = [delegate tab:tab
                            runContextMenu:@{
                              @"items" : DescribeMenu(model),
                              @"url" : base::SysUTF8ToNSString(params().page_url.spec()),
                              @"link" : base::SysUTF8ToNSString(params().link_url.spec()),
                            }];
      command = [picked[@"command"] isKindOfClass:NSNumber.class] ? picked[@"command"] : nil;
      flags = [picked[@"flags"] isKindOfClass:NSNumber.class] ? picked[@"flags"] : nil;
      path = [picked[@"path"] isKindOfClass:NSArray.class] ? picked[@"path"] : nil;
    } else {
      [delegate tab:tab didShowContextMenu:DescribeMenu(model)];
    }
    if (!weak) {
      return true;
    }
    ui::MenuModel* owner = nullptr;
    size_t index = 0;
    const bool found = command && FindPicked(model, path, command.intValue, &owner, &index);
    if (command && TestFlag("contextMenu")) {
      const std::string where =
          !found            ? "not found"
          : owner == model ? "top level"
                           : "submenu [" + base::UTF16ToUTF8(owner->GetLabelAt(0)) + ", …]";
      os_log(OS_LOG_DEFAULT, "[airc-menu] pick %d: %{public}s", command.intValue,
             where.c_str());
    }
    if (found && owner->IsEnabledAt(index)) {
      owner->ActivatedAt(index, flags.intValue);
    }
    if (weak) {
      MenuClosed(model);
    }
    return true;
  }

  static NSMenuItem* MenuItemByID(ui::MenuModel* model, NSMenu* menu, int command_id) {
    for (size_t i = 0; model && i < model->GetItemCount() && i < static_cast<size_t>(menu.numberOfItems); ++i) {
      NSMenuItem* item = [menu itemAtIndex:i];
      if (model->GetCommandIdAt(i) == command_id) return item;
      ui::MenuModel* sub = model->GetSubmenuModelAt(i);
      // MenuControllerCocoa builds one item per model item (hidden ones too); only a submenu with no visible items
      // becomes a lone "(empty)" item, which has no command to find.
      if (sub && item.hasSubmenu && item.submenu.numberOfItems == static_cast<NSInteger>(sub->GetItemCount())) {
        if (NSMenuItem* found = MenuItemByID(sub, item.submenu, command_id)) return found;
      }
    }
    return nil;
  }

  NSView* __weak parent_view_ = nil;
  MenuControllerCocoa* __strong menu_controller_ = nil;
  MenuControllerCocoaDelegateImpl* __strong menu_controller_delegate_ = nil;
  std::unique_ptr<ui::SimpleMenuModel> space_menu_;
  std::vector<std::string> space_ids_;
  std::vector<std::string> host_items_;
  std::vector<ContextMenuShare> shares_;
  base::WeakPtrFactory<AircContextMenu> weak_factory_{this};
};

class AircViewDelegate : public ChromeWebContentsViewDelegateViewsMac {
 public:
  explicit AircViewDelegate(content::WebContents* contents)
      : ChromeWebContentsViewDelegateViewsMac(contents), contents_(contents) {}

  NSObject<RenderWidgetHostViewMacDelegate>* GetDelegateForHost(
      content::RenderWidgetHost* render_widget_host,
      bool is_popup) override {
    return is_popup ? nil : CreatePageViewDelegate(render_widget_host);
  }

  std::unique_ptr<RenderViewContextMenuBase> BuildMenu(
      content::RenderFrameHost& render_frame_host,
      const content::ContextMenuParams& params) override {
    content::RenderWidgetHostView* view = contents_->GetRenderWidgetHostView();
    if (view && DockedFrontendHost(contents_)) {
      // DevTools' own items only (no page or share items), shown through the
      // window's widget.
      auto menu = std::make_unique<AircContextMenu>(
          render_frame_host, params, paste_enabled_, paste_and_match_style_enabled_,
          view->GetNativeView().GetNativeNSView());
      menu->Init();
      return menu;
    }
    if (!TabOf(contents_) || !view) {
      return ChromeWebContentsViewDelegateViewsMac::BuildMenu(render_frame_host,
                                                              params);
    }
    auto menu = std::make_unique<AircContextMenu>(
        render_frame_host, params, paste_enabled_, paste_and_match_style_enabled_,
        view->GetNativeView().GetNativeNSView());
    menu->Init();
    menu->ArrangeLikeDia();
    menu->RemoveViewlessItems();
    menu->AddHostItems();
    menu->AddShareItems();
    return menu;
  }

  void OnPerformingDrop(const content::DropData& drop_data,
                        DropCompletionCallback callback) override {
    if (TabOf(contents_) && InstallDroppedExtensions(contents_, drop_data)) {
      std::move(callback).Run(std::nullopt);
      return;
    }
    ChromeWebContentsViewDelegateViewsMac::OnPerformingDrop(drop_data,
                                                            std::move(callback));
  }

  void BuildMenuAsync(
      content::RenderFrameHost& render_frame_host,
      const content::ContextMenuParams& params,
      base::OnceCallback<void(std::unique_ptr<RenderViewContextMenuBase>)> callback)
      override {
    if (!TabOf(contents_) && !DockedFrontendHost(contents_)) {
      ChromeWebContentsViewDelegateViewsMac::BuildMenuAsync(render_frame_host, params,
                                                            std::move(callback));
      return;
    }
    tabs::TabInterface* tab_interface = tabs::TabInterface::MaybeGetFromContents(contents_);
    if (tab_interface && !tab_interface->IsActivated()) {
      contents_->Focus();
    }
    std::optional<ui::DataTransferEndpoint> data_dst;
    if (params.page_url.is_valid()) {
      data_dst.emplace(params.page_url,
                       ui::DataTransferEndpointOptions{
                           .notify_if_restricted = false,
                           .off_the_record =
                               contents_->GetBrowserContext()->IsOffTheRecord(),
                       });
    }
    ui::Clipboard::GetForCurrentThread()->ReadAvailableTypes(
        ui::ClipboardBuffer::kCopyPaste, data_dst,
        base::BindOnce(&AircViewDelegate::OnReadAvailableTypes, weak_factory_.GetWeakPtr(),
                       render_frame_host.GetGlobalId(),
                       AddContextMenuParamsPropertiesFromPreferences(contents_, params),
                       data_dst, std::move(callback)));
  }

 private:
  void OnReadAvailableTypes(
      content::GlobalRenderFrameHostId frame_id,
      const content::ContextMenuParams& params,
      std::optional<ui::DataTransferEndpoint> data_dst,
      base::OnceCallback<void(std::unique_ptr<RenderViewContextMenuBase>)> callback,
      std::vector<std::u16string> types) {
    paste_enabled_ = !types.empty();
    ui::Clipboard::GetForCurrentThread()->GetAllAvailableFormats(
        ui::ClipboardBuffer::kCopyPaste, std::move(data_dst),
        base::BindOnce(&AircViewDelegate::OnGetAllAvailableFormats,
                       weak_factory_.GetWeakPtr(), frame_id, params, std::move(callback)));
  }

  void OnGetAllAvailableFormats(
      content::GlobalRenderFrameHostId frame_id,
      const content::ContextMenuParams& params,
      base::OnceCallback<void(std::unique_ptr<RenderViewContextMenuBase>)> callback,
      base::flat_set<ui::ClipboardFormatType> formats) {
    paste_and_match_style_enabled_ =
        formats.contains(ui::ClipboardFormatType::PlainTextType());
    content::RenderFrameHost* frame = content::RenderFrameHost::FromID(frame_id);
    if (!frame) {
      std::move(callback).Run(nullptr);
      return;
    }
    std::move(callback).Run(BuildMenu(*frame, params));
  }

  raw_ptr<content::WebContents> contents_;
  bool paste_enabled_ = false;
  bool paste_and_match_style_enabled_ = false;
  base::WeakPtrFactory<AircViewDelegate> weak_factory_{this};
};

}

std::unique_ptr<content::WebContentsViewDelegate> CreateViewDelegate(
    content::WebContents* contents) {
  return std::make_unique<AircViewDelegate>(contents);
}

}
