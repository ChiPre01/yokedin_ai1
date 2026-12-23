import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:yoked_in/group_chat/group_chat_model.dart';
import 'package:yoked_in/group_chat/group_schedule_models.dart';
import 'package:yoked_in/provider/group_chat_provider.dart';
import 'package:yoked_in/theme/app_theme.dart';
import 'package:yoked_in/theme/app_widgets.dart';
import 'package:yoked_in/widgets/utilis.dart';

/// The team calendar, where admins put birthdays, meet ups and other events.
///
/// An event becomes a "Reminder: ..." message in the team chat at 00:00 on its
/// day. Only admins can add or remove an event.
class GroupRemindersScreen extends ConsumerStatefulWidget {
  const GroupRemindersScreen({super.key, required this.group});

  final GroupModel group;

  @override
  ConsumerState<GroupRemindersScreen> createState() =>
      _GroupRemindersScreenState();
}

class _GroupRemindersScreenState extends ConsumerState<GroupRemindersScreen> {
  final _titleController = TextEditingController();
  late DateTime _visibleMonth;
  late DateTime _selectedDay;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _visibleMonth = DateTime(now.year, now.month);
    _selectedDay = DateTime(now.year, now.month, now.day);
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  String get _currentUserId => FirebaseAuth.instance.currentUser?.uid ?? '';

  Future<void> _addEvent() async {
    if (_titleController.text.trim().isEmpty) {
      showAppSnackbar(
        context: context,
        type: SnackbarType.error,
        description: 'Give the event a name',
      );
      return;
    }

    setState(() => _saving = true);
    final result = await ref.read(groupChatServiceProvider).addReminder(
      groupId: widget.group.groupId,
      title: _titleController.text,
      eventDate: _selectedDay,
    );
    if (!mounted) return;
    setState(() => _saving = false);

    if (result == 'success') {
      _titleController.clear();
      showAppSnackbar(
        context: context,
        type: SnackbarType.success,
        description:
            'Event set for ${DateFormat('d MMM yyyy').format(_selectedDay)}',
      );
    } else {
      showAppSnackbar(
        context: context,
        type: SnackbarType.error,
        description: result,
      );
    }
  }

  Future<void> _deleteEvent(String reminderId) async {
    final result = await ref
        .read(groupChatServiceProvider)
        .deleteReminder(widget.group.groupId, reminderId);
    if (!mounted) return;
    if (result != 'success') {
      showAppSnackbar(
        context: context,
        type: SnackbarType.error,
        description: result,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final reminders = ref.watch(groupRemindersProvider(widget.group.groupId));
    // Live admins, falling back to the copy of the group passed in.
    final liveGroup =
        ref.watch(groupStreamProvider(widget.group.groupId)).value;
    final isAdmin = (liveGroup?.admins ?? widget.group.admins).contains(
      _currentUserId,
    );
    final palette = context.palette;
    final stats = reminders.value?.length ?? 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Team calendar'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: AppPill(
                label: '$stats event${stats == 1 ? '' : 's'}',
                icon: Icons.event_available_outlined,
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: [
          Row(
            children: [
              Icon(Icons.groups_outlined, size: 15, color: palette.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  widget.group.groupName,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.muted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildCalendar(reminders.value ?? const <GroupReminder>[]),
          const SizedBox(height: 18),
          if (!isAdmin)
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: palette.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: palette.warning.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 18, color: palette.warning),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      'Only admin(s) can set events.',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: palette.warning,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SectionLabel('New event'),
          AppCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                TextField(
                  controller: _titleController,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    hintText: 'Birthday, meet up...',
                    prefixIcon: Icon(Icons.edit_calendar_outlined, size: 19),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Icon(
                            Icons.schedule,
                            size: 15,
                            color: palette.muted,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '${DateFormat('d MMM yyyy').format(_selectedDay)} at 00:00',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: palette.muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton(
                      onPressed: _saving ? null : _addEvent,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 22),
                      ),
                      child: _saving
                          ? const SizedBox(
                              height: 16,
                              width: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Set reminder'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const SectionLabel('Events'),
          reminders.when(
            data: (events) {
              if (events.isEmpty) {
                return const AppCard(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: AppEmptyState(
                    icon: Icons.event_note_outlined,
                    title: 'No events yet',
                    message: 'Pick a day above and set the first event.',
                  ),
                );
              }
              return Column(
                children: [
                  for (final event in events)
                    _EventTile(
                      title: event.title,
                      date: event.eventDate,
                      isPast: event.eventDate.isBefore(
                        DateTime(
                          DateTime.now().year,
                          DateTime.now().month,
                          DateTime.now().day,
                        ),
                      ),
                      onDelete: isAdmin
                          ? () => _deleteEvent(event.reminderId)
                          : null,
                    ),
                ],
              );
            },
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, _) => Text('Could not load events: $error'),
          ),
        ],
      ),
    );
  }

  Widget _buildCalendar(List<GroupReminder> events) {
    final palette = context.palette;
    final firstOfMonth = DateTime(_visibleMonth.year, _visibleMonth.month);
    final daysInMonth =
        DateTime(_visibleMonth.year, _visibleMonth.month + 1, 0).day;
    final leadingBlanks = firstOfMonth.weekday % 7;

    final eventDays = events
        .map(
          (event) => DateTime(
            event.eventDate.year,
            event.eventDate.month,
            event.eventDate.day,
          ),
        )
        .toSet();

    return AppCard(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
      child: Column(
        children: [
          Row(
            children: [
              _MonthArrow(
                icon: Icons.chevron_left,
                onTap: () => setState(() {
                  _visibleMonth =
                      DateTime(_visibleMonth.year, _visibleMonth.month - 1);
                }),
              ),
              Expanded(
                child: Center(
                  child: Text(
                    DateFormat('MMMM yyyy').format(_visibleMonth),
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: palette.text,
                    ),
                  ),
                ),
              ),
              _MonthArrow(
                icon: Icons.chevron_right,
                onTap: () => setState(() {
                  _visibleMonth =
                      DateTime(_visibleMonth.year, _visibleMonth.month + 1);
                }),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              for (final label in const ['S', 'M', 'T', 'W', 'T', 'F', 'S'])
                Expanded(
                  child: Center(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: palette.muted,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          GridView.count(
            crossAxisCount: 7,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (var i = 0; i < leadingBlanks; i++) const SizedBox(),
              for (var day = 1; day <= daysInMonth; day++)
                _buildDay(day, eventDays),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDay(int day, Set<DateTime> eventDays) {
    final palette = context.palette;
    final scheme = context.colors;
    final date = DateTime(_visibleMonth.year, _visibleMonth.month, day);
    final isSelected = date.year == _selectedDay.year &&
        date.month == _selectedDay.month &&
        date.day == _selectedDay.day;
    final today = DateTime.now();
    final isToday =
        date.year == today.year && date.month == today.month && date.day == today.day;
    final hasEvent = eventDays.contains(date);

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _selectedDay = date),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: isSelected ? scheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: isToday && !isSelected
              ? Border.all(color: scheme.primary.withValues(alpha: 0.5))
              : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$day',
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? scheme.onPrimary : palette.text,
              ),
            ),
            const SizedBox(height: 3),
            Container(
              height: 4,
              width: 4,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: hasEvent
                    ? (isSelected ? scheme.onPrimary : scheme.primary)
                    : Colors.transparent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthArrow extends StatelessWidget {
  const _MonthArrow({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        height: 34,
        width: 34,
        decoration: BoxDecoration(
          color: palette.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 19, color: palette.text),
      ),
    );
  }
}

class _EventTile extends StatelessWidget {
  const _EventTile({
    required this.title,
    required this.date,
    required this.isPast,
    this.onDelete,
  });

  final String title;
  final DateTime date;
  final bool isPast;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final accent = isPast ? palette.muted : context.colors.primary;

    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      child: Row(
        children: [
          Container(
            height: 38,
            width: 38,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(Icons.event, size: 19, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: isPast ? palette.muted : palette.text,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  DateFormat('EEE, d MMM yyyy').format(date),
                  style: TextStyle(fontSize: 11.5, color: palette.muted),
                ),
              ],
            ),
          ),
          if (onDelete != null)
            IconButton(
              onPressed: onDelete,
              icon: Icon(
                Icons.delete_outline,
                size: 19,
                color: palette.danger,
              ),
              tooltip: 'Delete event',
            )
          else if (isPast)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: AppPill(label: 'Past', color: palette.muted, dense: true),
            )
          else
            const SizedBox(width: 12),
        ],
      ),
    );
  }
}
