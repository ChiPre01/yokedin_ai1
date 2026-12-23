import 'package:cloud_firestore/cloud_firestore.dart';

/// One event that a team admin put on the team calendar.
///
/// The event becomes a chat message at 00:00 on [eventDate], so [posted] is
/// what stops the same event from being announced twice.
class GroupReminder {
  final String reminderId;
  final String groupId;
  final String title;
  final DateTime eventDate;
  final String createdBy;
  final DateTime? createdAt;
  final bool posted;

  const GroupReminder({
    required this.reminderId,
    required this.groupId,
    required this.title,
    required this.eventDate,
    this.createdBy = '',
    this.createdAt,
    this.posted = false,
  });

  factory GroupReminder.fromMap(Map<String, dynamic> map) {
    final rawDate = map['eventDate'];
    return GroupReminder(
      reminderId: map['reminderId'] ?? '',
      groupId: map['groupId'] ?? '',
      title: map['title'] ?? '',
      eventDate: rawDate is Timestamp
          ? rawDate.toDate()
          : rawDate is DateTime
          ? rawDate
          : DateTime.now(),
      createdBy: map['createdBy'] ?? '',
      createdAt: map['createdAt'] is Timestamp
          ? (map['createdAt'] as Timestamp).toDate()
          : null,
      posted: map['posted'] ?? false,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'reminderId': reminderId,
      'groupId': groupId,
      'title': title,
      'eventDate': Timestamp.fromDate(eventDate),
      'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
      'posted': posted,
    };
  }
}

/// A person who asked to join a team and waits for an admin to decide.
class GroupJoinRequest {
  final String userId;
  final String groupId;
  final String name;
  final String? photoURL;
  final DateTime? createdAt;

  const GroupJoinRequest({
    required this.userId,
    required this.groupId,
    required this.name,
    this.photoURL,
    this.createdAt,
  });

  factory GroupJoinRequest.fromMap(Map<String, dynamic> map) {
    final rawDate = map['createdAt'];
    return GroupJoinRequest(
      userId: map['userId'] ?? '',
      groupId: map['groupId'] ?? '',
      name: map['name'] ?? 'Someone',
      photoURL: map['photoURL'],
      createdAt: rawDate is Timestamp ? rawDate.toDate() : null,
    );
  }
}
