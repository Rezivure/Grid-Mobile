import Foundation
import UserNotifications

/// Localized user-visible strings for the extension (see <lang>.lproj/Localizable.strings).
enum NSEStrings {
    static let sosTitle = String(localized: "notification.sos.title", defaultValue: "🆘 Emergency Alert", comment: "Title of a critical SOS push notification.")
    static let sosBody = String(localized: "notification.sos.body", defaultValue: "SOS alert from a Grid member", comment: "Body of an SOS push notification when no summary is available.")
    static let geofenceBody = String(localized: "notification.geofence.body", defaultValue: "Geofence event", comment: "Body of a geofence push notification when no summary is available.")
    static let unknownSender = String(localized: "notification.sender.unknown", defaultValue: "Someone", comment: "Notification title used when the sender's name is unknown.")
    static let sentMessageBody = String(localized: "notification.message.sentBody", defaultValue: "sent a message", comment: "Notification body under the sender's name (the title).")
    static let newMessageBody = String(localized: "notification.message.fallbackBody", defaultValue: "New message", comment: "Notification body for a text message whose content is unavailable.")
    static let newActivityBody = String(localized: "notification.activity.fallbackBody", defaultValue: "New activity in Grid", comment: "Generic notification body when the event cannot be read. 'Grid' is the app name.")
}

/// Classifies Matrix events and decides how to format (or suppress) notifications.
enum NotificationAction {
    case suppress                           // Don't show notification (location, avatar, map icon events)
    case showDefault                        // Show fallback "New activity in Grid"
    case showMessage(title: String, body: String)  // Show formatted notification
    case showCritical(title: String, body: String)  // Critical alert (SOS)
}

final class EventClassifier {
    
    /// Classify based on a pre-cached event hint from the main app
    static func classify(hint: EventHint) -> NotificationAction {
        let type = hint.type.lowercased()
        
        // Suppress silent/background event types
        if type == "m.location" { return .suppress }
        if type.hasPrefix("m.avatar") { return .suppress }
        if type.hasPrefix("m.map.icon") { return .suppress }
        
        // SOS / Emergency
        if type == "sos" || type == "m.sos.alert" {
            let title = NSEStrings.sosTitle
            let body = hint.summary ?? NSEStrings.sosBody
            return .showCritical(title: title, body: body)
        }
        
        // Geofence
        if type == "geofence" || type.hasPrefix("m.geofence") {
            let body = hint.summary ?? NSEStrings.geofenceBody
            return .showMessage(title: "Grid", body: body)
        }
        
        // Text message (future chat feature)
        if type == "m.text" || type == "m.room.message" {
            let sender = hint.senderName ?? NSEStrings.unknownSender
            let body = hint.summary ?? NSEStrings.sentMessageBody
            return .showMessage(title: sender, body: body)
        }
        
        return .showDefault
    }
    
    /// Classify based on a fetched (unencrypted) Matrix event
    static func classify(event: MatrixEvent) -> NotificationAction {
        // If the event is encrypted and we can't decrypt, show fallback
        if event.type == "m.room.encrypted" {
            return .showDefault
        }
        
        // For unencrypted m.room.message, check msgtype
        if event.type == "m.room.message", let msgtype = event.content?.msgtype {
            switch msgtype {
            case "m.location":
                return .suppress
            case _ where msgtype.hasPrefix("m.avatar"):
                return .suppress
            case _ where msgtype.hasPrefix("m.map.icon"):
                return .suppress
            case "m.text":
                let body = event.content?.body ?? NSEStrings.newMessageBody
                return .showMessage(title: "Grid", body: body)
            default:
                return .showDefault
            }
        }
        
        // Room member events, etc.
        if event.type == "m.room.member" {
            return .suppress  // Don't notify on join/leave
        }
        
        return .showDefault
    }
    
    /// Apply the classification to a notification content object
    static func apply(action: NotificationAction, to content: UNMutableNotificationContent) -> Bool {
        switch action {
        case .suppress:
            // Return false to indicate notification should be suppressed
            return false
            
        case .showDefault:
            content.title = "Grid"
            content.body = NSEStrings.newActivityBody
            content.sound = .default
            return true
            
        case .showMessage(let title, let body):
            content.title = title
            content.body = body
            content.sound = .default
            return true
            
        case .showCritical(let title, let body):
            content.title = title
            content.body = body
            content.sound = UNNotificationSound.defaultCritical
            content.interruptionLevel = .critical
            return true
        }
    }
}
