import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/permissions/permission_service.dart';
import '../../auth/phone_number_input.dart';
import '../models/role_model.dart';
import '../models/user_model.dart';
import '../repositories/role_repository.dart';
import '../repositories/user_repository.dart';
import '../../../app/theme/brand.dart';

/// Users & Roles management - deliberately minimal per the task's own
/// "do not overbuild the UI" instruction: view users, assign a role,
/// activate/deactivate, view a role's permissions. Custom-role creation
/// is supported (the architecture allows it - see
/// RoleRepository.createCustomRole) via a simple name-entry dialog, not
/// a full permission-matrix editor.
class UsersRolesScreen extends StatefulWidget {
  const UsersRolesScreen({super.key});

  @override
  State<UsersRolesScreen> createState() => _UsersRolesScreenState();
}

class _UsersRolesScreenState extends State<UsersRolesScreen> {
  List<UserModel> _users = [];
  List<RoleModel> _roles = [];
  bool _loading = true;
  bool _isUnmanagedAdmin = false;

  /// Team size the subscription currently allows, owner included.
  int _teamLimit = 1;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  Future<void> _load() async {
    // Self-corrects if the subscription has lapsed since this screen
    // was last opened - the team shown below is always up to date,
    // not just whatever it was the day it lapsed.
    await UserRepository.instance.enforceTeamLimit();

    final users = await UserRepository.instance.getAll();
    final roles = await RoleRepository.instance.getAll();
    final isUnmanaged = await PermissionService.isUnmanagedAdmin();
    final limit = await UserRepository.instance.teamLimit();

    if (!mounted) return;

    setState(() {
      _users = users;
      _roles = roles;
      _isUnmanagedAdmin = isUnmanaged;
      _teamLimit = limit;
      _loading = false;
    });
  }

  String _roleName(String roleId) {
    for (final role in _roles) {
      if (role.id == roleId) return role.name;
    }
    return 'Unknown role';
  }

  Future<void> _toggleActive(UserModel user) async {
    try {
      await UserRepository.instance.setActive(user, !user.isActive);
      if (!mounted) return;
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _assignRole(UserModel user) async {
    final selected = await showDialog<RoleModel>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text('Assign role to ${user.name}'),
        children: [
          for (final role in _roles)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, role),
              child: Text(role.name),
            ),
        ],
      ),
    );

    if (selected == null) return;

    try {
      await UserRepository.instance.assignRole(user, selected);
      if (!mounted) return;
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _addUser() async {
    final nameController = TextEditingController();
    final mobileController = TextEditingController();
    RoleModel? selectedRole = _roles.isNotEmpty ? _roles.first : null;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Add User'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                textInputAction: TextInputAction.next,
                controller: nameController,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              TextField(
                textInputAction: TextInputAction.next,
                controller: mobileController,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Mobile Number'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<RoleModel>(
                initialValue: selectedRole,
                decoration: const InputDecoration(labelText: 'Role'),
                items: [
                  for (final role in _roles)
                    DropdownMenuItem(value: role, child: Text(role.name)),
                ],
                onChanged: (value) =>
                    setDialogState(() => selectedRole = value),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );

    final name = nameController.text.trim();
    final typedMobile = mobileController.text.trim();
    nameController.dispose();
    mobileController.dispose();

    if (confirmed != true || name.isEmpty || selectedRole == null) return;

    // Sign-in is by mobile number, so a wrong digit here means that
    // person can never be recognised on this phone and nothing would
    // ever explain why. Same rule as the login screen.
    final mobile = PhoneNumberInput.normalise(typedMobile);
    if (mobile == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Enter a valid 10-digit mobile number.'),
        ),
      );
      return;
    }

    try {
      await UserRepository.instance.createUser(
        name: name,
        mobileNumber: mobile,
        roleId: selectedRole!.id,
      );
      if (!mounted) return;
      _load();
    } on TeamLimitExceededException catch (limitError) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            limitError.isSubscribed
                ? 'Your plan allows ${limitError.limit} team member'
                    '${limitError.limit == 1 ? '' : 's'}, owner included. '
                    'Remove or deactivate someone first.'
                : 'Add a subscription to add team members beyond the '
                    'owner - the free plan allows ${limitError.limit}.',
          ),
          action: limitError.isSubscribed
              ? null
              : SnackBarAction(
                  label: 'Subscribe',
                  onPressed: () => context.push('/subscription'),
                ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _addCustomRole() async {
    final controller = TextEditingController();

    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('New Custom Role'),
        content: TextField(
          textInputAction: TextInputAction.next,
          controller: controller,
          decoration: const InputDecoration(labelText: 'Role Name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );

    controller.dispose();

    if (name == null || name.trim().isEmpty) return;

    try {
      await RoleRepository.instance.createCustomRole(
        name: name.trim(),
        sortOrder: (_roles.length + 1) * 10,
      );
      if (!mounted) return;
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _viewRolePermissions(RoleModel role) async {
    final permissions = await RoleRepository.instance.getPermissionsForRole(
      role.id,
    );

    if (!mounted) return;

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${role.name} - Permissions'),
        content: SizedBox(
          width: double.maxFinite,
          child: permissions.isEmpty
              ? const Text('No permissions granted.')
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final permission in permissions)
                      Text('• ${permission.code}'),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Users & Roles')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                if (_isUnmanagedAdmin)
                  Card(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline, size: 18),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'You are signed in as the default Company '
                              'Admin - no user record has been created '
                              'for your number yet. Adding users below '
                              'does not affect your own access.',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                const SizedBox(height: 12),

                // Users and roles are not part of the cloud backup and
                // are resolved from the number signed in on THIS phone
                // (PermissionService). Someone signing in on their own
                // phone gets their own empty company, so say that here
                // rather than let an owner assume otherwise.
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Icon(Icons.phone_android_outlined, size: 18),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'These roles apply to people using this phone. '
                            'Someone signing in on their own phone starts a '
                            'separate, empty company - they do not see this '
                            'godown\'s records.',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Users',
                            style: Theme.of(context).textTheme.titleMedium),
                        Text(
                          '${1 + _users.where((u) => u.isActive).length} of '
                          '$_teamLimit team members used (owner included)',
                          style: const TextStyle(
                              fontSize: 11.5, color: Brand.inkMuted),
                        ),
                      ],
                    ),
                    TextButton.icon(
                      onPressed: _addUser,
                      icon: const Icon(Icons.person_add_alt, size: 18),
                      label: const Text('Add User'),
                    ),
                  ],
                ),

                if (_users.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'No users added yet.',
                      style: TextStyle(color: Brand.inkMuted),
                    ),
                  ),

                for (final user in _users)
                  Card(
                    child: ListTile(
                      title: Text(user.name),
                      subtitle: Text(
                        '${user.mobileNumber}  •  '
                        '${_roleName(user.roleId)}'
                        '${!user.isActive ? '  •  Inactive' : ''}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.badge_outlined, size: 20),
                            tooltip: 'Assign Role',
                            onPressed: () => _assignRole(user),
                          ),
                          Switch(
                            value: user.isActive,
                            onChanged: (_) => _toggleActive(user),
                          ),
                        ],
                      ),
                    ),
                  ),

                const SizedBox(height: 20),

                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Roles', style: Theme.of(context).textTheme.titleMedium),
                    TextButton.icon(
                      onPressed: _addCustomRole,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Custom Role'),
                    ),
                  ],
                ),

                for (final role in _roles)
                  Card(
                    child: ListTile(
                      title: Text(role.name),
                      subtitle: Text(role.isSystem ? 'Built-in' : 'Custom'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _viewRolePermissions(role),
                    ),
                  ),
              ],
            ),
    );
  }
}
