<template>
    <v-dialog width="960" v-model="showState">
        <v-card>
            <template #title>
                <div class="d-flex align-center">
                    <span class="text-h4">{{ tt('Recognition Tasks') }}</span>
                    <v-spacer></v-spacer>
                    <v-btn variant="plain" :icon="true" :disabled="loading" @click="loadTasks()">
                        <v-icon :icon="mdiRefresh" />
                        <v-tooltip activator="parent">{{ tt('Refresh') }}</v-tooltip>
                    </v-btn>
                </div>
            </template>

            <v-card-text class="pa-0">
                <div class="d-flex" style="height: 620px">
                    <div class="task-list flex-shrink-0 overflow-y-auto" style="width: 320px">
                        <v-list density="compact" v-if="tasks.length > 0">
                            <v-list-item v-for="task in tasks" :key="task.taskId"
                                         :active="selectedTaskId === task.taskId"
                                         color="primary"
                                         @click="selectTask(task)">
                                <template #prepend>
                                    <div class="d-flex align-center">
                                        <v-img :src="getImageUrl(task.taskId)" width="40" height="40" cover
                                               class="rounded me-2 flex-shrink-0" />
                                        <v-icon :icon="getStatusIcon(task)" :color="getStatusColor(task)" />
                                    </div>
                                </template>
                                <template #title>
                                    <div class="d-flex align-center">
                                        <span class="text-body-2">{{ getSourceName(task.source) }}</span>
                                        <v-spacer></v-spacer>
                                        <span class="text-caption text-medium-emphasis">{{ formatTime(task.createdAt) }}</span>
                                    </div>
                                </template>
                                <template #subtitle>
                                    <div class="text-caption">{{ getTaskStatusText(task) }}</div>
                                    <div class="text-caption text-truncate" v-if="task.reviewNote">{{ task.reviewNote }}</div>
                                </template>
                            </v-list-item>
                        </v-list>
                        <div class="pa-6 text-center text-medium-emphasis" v-else>
                            {{ loading ? tt('Loading...') : tt('No recognition tasks') }}
                        </div>
                    </div>

                    <div class="flex-grow-1 overflow-y-auto pa-4" v-if="selectedTask">
                        <div class="d-flex align-center flex-wrap ga-2 mb-2">
                            <v-chip size="small" :color="getStatusColor(selectedTask)" variant="tonal">{{ getTaskStatusText(selectedTask) }}</v-chip>
                            <span class="text-body-2">{{ getSourceName(selectedTask.source) }}</span>
                            <v-chip size="small" color="primary" variant="tonal" v-if="selectedTask.reviewed">{{ tt('Reviewed') }}</v-chip>
                            <v-spacer></v-spacer>
                            <span class="text-caption text-medium-emphasis">{{ formatTime(selectedTask.createdAt) }}</span>
                        </div>

                        <v-alert v-if="selectedTask.errorMessage" type="error" variant="tonal" density="compact" class="mb-3">
                            {{ selectedTask.errorMessage }}
                        </v-alert>

                        <div class="mb-4">
                            <div class="text-subtitle-2 mb-1">{{ tt('Uploaded Image') }}</div>
                            <v-img :src="getImageUrl(selectedTask.taskId)" max-height="220" cover
                                   class="rounded border image-preview" @click="showImagePreview = true" />
                            <div class="text-caption text-medium-emphasis mt-1">{{ tt('Click image to view full size') }}</div>
                        </div>

                        <div class="text-subtitle-2 mb-1">{{ tt('Recognized Result') }} ({{ transactions.length }})</div>
                        <div class="border rounded mb-4" v-if="transactions.length > 0">
                            <template v-for="(item, index) in transactions" :key="index">
                                <v-divider v-if="index > 0"></v-divider>
                                <div class="pa-3">
                                    <div class="d-flex align-center">
                                        <span class="text-body-2 font-weight-medium text-truncate">{{ item.comment || tt('No comment') }}</span>
                                        <v-spacer></v-spacer>
                                        <span class="text-body-2 font-weight-medium ms-2" :class="getAmountColorClass(item)">{{ formatAmount(item) }}</span>
                                    </div>
                                    <div class="text-caption text-medium-emphasis mt-1 d-flex flex-wrap ga-2">
                                        <span>{{ getTypeName(item.type) }}</span>
                                        <span v-if="getCategoryName(item.categoryId)">{{ getCategoryName(item.categoryId) }}</span>
                                        <span v-if="getAccountName(item.sourceAccountId)">{{ getAccountName(item.sourceAccountId) }}</span>
                                        <template v-if="item.destinationAccountId">
                                            <span>→ {{ getAccountName(item.destinationAccountId) }}</span>
                                        </template>
                                        <span v-if="item.time">{{ formatTime(item.time) }}</span>
                                        <span v-if="getTagNames(item.tagIds)">{{ getTagNames(item.tagIds) }}</span>
                                    </div>
                                </div>
                            </template>
                        </div>
                        <div class="text-medium-emphasis text-body-2 mb-4" v-else>{{ tt('No recognized transaction') }}</div>

                        <div class="d-flex align-center mb-1">
                            <span class="text-subtitle-2">{{ tt('Review Note') }}</span>
                            <v-spacer></v-spacer>
                            <v-btn size="small" variant="text" v-if="note" @click="note = ''">{{ tt('Clear') }}</v-btn>
                        </div>

                        <div class="d-flex flex-wrap ga-2 mb-2">
                            <v-chip v-for="quickNote in quickNotes" :key="quickNote"
                                    size="small" color="primary" variant="tonal"
                                    @click="appendQuickNote(tt(quickNote))">{{ tt(quickNote) }}</v-chip>
                        </div>

                        <v-textarea v-model="note" variant="outlined" rows="3" density="compact" hide-details
                                    :placeholder="tt('Describe what is wrong with the recognition result')"></v-textarea>
                        <div class="text-caption text-medium-emphasis mt-1 mb-3">{{ tt('Review notes are saved with the image and final result as training material') }}</div>

                        <div class="d-flex align-center flex-wrap ga-2">
                            <v-btn color="primary" :loading="saving" :disabled="saving" @click="saveReview">{{ tt('Save Review Note') }}</v-btn>
                            <v-spacer></v-spacer>
                            <v-btn color="warning" variant="tonal" v-if="canUndoImport" :loading="undoing" :disabled="undoing" @click="undoImport">{{ tt('Undo Auto Import') }}</v-btn>
                            <v-btn color="error" variant="tonal" :disabled="undoing || deleting" @click="deleteTask">{{ tt('Delete Task') }}</v-btn>
                        </div>
                    </div>

                    <div class="flex-grow-1 d-flex align-center justify-center text-medium-emphasis" v-else-if="!loading">
                        {{ tt('Select a recognition task to view details') }}
                    </div>
                </div>
            </v-card-text>
        </v-card>
    </v-dialog>

    <v-dialog v-model="showImagePreview" max-width="95vw">
        <v-img v-if="selectedTask" :src="getImageUrl(selectedTask.taskId)" contain
               class="preview-full rounded" @click="showImagePreview = false" />
    </v-dialog>

    <snack-bar ref="snackbar" />
    <confirm-dialog ref="confirmDialog" />
</template>

<script setup lang="ts">
import SnackBar from '@/components/desktop/SnackBar.vue';
import ConfirmDialog from '@/components/desktop/ConfirmDialog.vue';

import { ref, computed, watch, onBeforeUnmount, useTemplateRef } from 'vue';

import { useI18n } from '@/locales/helpers.ts';

import { useAccountsStore } from '@/stores/account.ts';
import { useTransactionCategoriesStore } from '@/stores/transactionCategory.ts';
import { useTransactionTagsStore } from '@/stores/transactionTag.ts';

import type { RecognitionTask, RecognizedReceiptImageResponse } from '@/models/large_language_model.ts';

import { TransactionType } from '@/core/transaction.ts';

import {
    mdiAlertCircleOutline,
    mdiCheckCircleOutline,
    mdiClockOutline,
    mdiRefresh
} from '@mdi/js';

import services from '@/lib/services.ts';

type SnackBarType = InstanceType<typeof SnackBar>;
type ConfirmDialogType = InstanceType<typeof ConfirmDialog>;

const TASK_STATUS_PENDING = 0;
const TASK_STATUS_PROCESSING = 1;
const TASK_STATUS_FAILED = 3;

const REFRESH_INTERVAL = 2000;

const { tt } = useI18n();

const accountsStore = useAccountsStore();
const transactionCategoriesStore = useTransactionCategoriesStore();
const transactionTagsStore = useTransactionTagsStore();

const snackbar = useTemplateRef<SnackBarType>('snackbar');
const confirmDialog = useTemplateRef<ConfirmDialogType>('confirmDialog');

const showState = ref<boolean>(false);
const loading = ref<boolean>(false);
const saving = ref<boolean>(false);
const undoing = ref<boolean>(false);
const deleting = ref<boolean>(false);

const tasks = ref<RecognitionTask[]>([]);
const selectedTaskId = ref<string | null>(null);
const note = ref<string>('');
const showImagePreview = ref<boolean>(false);

const quickNotes: string[] = [
    'Incorrect amount',
    'Incorrect category',
    'Incorrect account',
    'Incorrect tags',
    'Extra transaction recognized',
    'Missing transaction'
];

let refreshTimer: ReturnType<typeof setTimeout> | undefined;

const selectedTask = computed<RecognitionTask | null>(() => {
    if (!selectedTaskId.value) {
        return null;
    }

    return tasks.value.find(task => task.taskId === selectedTaskId.value) ?? null;
});

const transactions = computed<RecognizedReceiptImageResponse[]>(() => selectedTask.value?.transactions ?? []);

const canUndoImport = computed<boolean>(() => {
    const task = selectedTask.value;

    if (!task || task.importUndone) {
        return false;
    }

    return !!task.imported || (task.importedCount ?? 0) > 0;
});

watch(selectedTaskId, () => {
    note.value = selectedTask.value?.reviewNote ?? '';
});

watch(showState, newValue => {
    if (!newValue) {
        showImagePreview.value = false;
        stopRefreshTimer();
    }
});

onBeforeUnmount(() => {
    stopRefreshTimer();
});

function open(): void {
    showState.value = true;
    loading.value = true;
    selectedTaskId.value = null;
    note.value = '';

    Promise.all([
        accountsStore.loadAllAccounts({ force: false }).catch(() => []),
        transactionCategoriesStore.loadAllCategories({ force: false }).catch(() => ({})),
        transactionTagsStore.loadAllTags({ force: false }).catch(() => [])
    ]).finally(() => {
        loadTasks();
    });
}

function stopRefreshTimer(): void {
    if (refreshTimer) {
        clearTimeout(refreshTimer);
        refreshTimer = undefined;
    }
}

function scheduleRefreshIfNeeded(): void {
    stopRefreshTimer();

    if (!showState.value) {
        return;
    }

    if (tasks.value.some(task => task.status === TASK_STATUS_PENDING || task.status === TASK_STATUS_PROCESSING)) {
        refreshTimer = setTimeout(() => {
            loadTasks(true);
        }, REFRESH_INTERVAL);
    }
}

async function loadTasks(silent: boolean = false): Promise<void> {
    if (!silent) {
        loading.value = true;
    }

    try {
        const response = await services.getRecognitionTasks({ limit: 50 });

        if (response.data && response.data.success && response.data.result) {
            tasks.value = response.data.result;

            if (selectedTaskId.value && !tasks.value.some(task => task.taskId === selectedTaskId.value)) {
                selectedTaskId.value = null;
            }
        } else if (!silent) {
            snackbar.value?.showError(tt('Unable to load recognition tasks'));
        }
    } catch (error) {
        if (!silent) {
            snackbar.value?.showError(error as string | { message: string });
        }
    } finally {
        loading.value = false;
        scheduleRefreshIfNeeded();
    }
}

function selectTask(task: RecognitionTask): void {
    selectedTaskId.value = task.taskId;
}

function getImageUrl(taskId: string): string {
    return services.getRecognitionTaskImageUrl(taskId);
}

function replaceTask(updated: RecognitionTask): void {
    const index = tasks.value.findIndex(task => task.taskId === updated.taskId);

    if (index >= 0) {
        tasks.value.splice(index, 1, updated);
    }
}

async function saveReview(): Promise<void> {
    const task = selectedTask.value;

    if (!task || saving.value) {
        return;
    }

    saving.value = true;

    try {
        const response = await services.reviewRecognitionTask({
            taskId: task.taskId,
            reviewNote: note.value.trim()
        });

        if (response.data && response.data.success && response.data.result) {
            replaceTask(response.data.result);
            note.value = response.data.result.reviewNote ?? '';
            snackbar.value?.showMessage('Review note saved');
        } else {
            snackbar.value?.showError(tt('Unable to save review note'));
        }
    } catch (error) {
        snackbar.value?.showError(error as string | { message: string });
    } finally {
        saving.value = false;
    }
}

function undoImport(): void {
    const task = selectedTask.value;

    if (!task || undoing.value) {
        return;
    }

    confirmDialog.value?.open(tt('Undo Auto Import'), tt('Delete the transactions created by this auto import? The task, image and review note will be kept.'), { color: 'warning' }).then(async () => {
        undoing.value = true;

        try {
            const response = await services.undoRecognitionTaskImport({ taskId: task.taskId });

            if (response.data && response.data.success && response.data.result) {
                replaceTask(response.data.result);
                snackbar.value?.showMessage('Import undone');
            } else {
                snackbar.value?.showError(tt('Unable to undo import'));
            }
        } catch (error) {
            snackbar.value?.showError(error as string | { message: string });
        } finally {
            undoing.value = false;
        }
    }).catch(() => {});
}

function deleteTask(): void {
    const task = selectedTask.value;

    if (!task || deleting.value) {
        return;
    }

    confirmDialog.value?.open(tt('Delete Task'), tt('Delete this recognition task? The task record and review note will be removed.'), { color: 'error' }).then(async () => {
        deleting.value = true;

        try {
            const response = await services.deleteRecognitionTask({ taskId: task.taskId });

            if (response.data && response.data.success) {
                tasks.value = tasks.value.filter(item => item.taskId !== task.taskId);
                selectedTaskId.value = tasks.value.length > 0 ? tasks.value[0]!.taskId : null;
                snackbar.value?.showMessage('Recognition task deleted');
            } else {
                snackbar.value?.showError(tt('Unable to delete recognition task'));
            }
        } catch (error) {
            snackbar.value?.showError(error as string | { message: string });
        } finally {
            deleting.value = false;
        }
    }).catch(() => {});
}

function appendQuickNote(text: string): void {
    const trimmed = note.value.trim();

    if (!trimmed) {
        note.value = text;
    } else if (!note.value.includes(text)) {
        note.value = trimmed + '；' + text;
    }
}

function isActive(task: RecognitionTask): boolean {
    return task.status === TASK_STATUS_PENDING || task.status === TASK_STATUS_PROCESSING;
}

function getStatusIcon(task: RecognitionTask): string {
    if (isActive(task)) {
        return mdiClockOutline;
    } else if (task.status === TASK_STATUS_FAILED) {
        return mdiAlertCircleOutline;
    }

    return mdiCheckCircleOutline;
}

function getStatusColor(task: RecognitionTask): string {
    if (isActive(task)) {
        return 'info';
    } else if (task.status === TASK_STATUS_FAILED) {
        return 'error';
    }

    return 'success';
}

function getTaskStatusText(task: RecognitionTask): string {
    if (isActive(task)) {
        return `${tt('Recognizing')} ${task.progress}%`;
    } else if (task.status === TASK_STATUS_FAILED) {
        return tt('Recognition failed');
    }

    const parts: string[] = [tt('Completed')];

    if (task.importUndone) {
        parts.push(tt('Import undone'));
    } else if (task.imported || (task.importedCount ?? 0) > 0) {
        parts.push(`${tt('Imported')} ${task.importedCount ?? 0}`);
    }

    return parts.join(' · ');
}

function getSourceName(source?: string): string {
    switch (source) {
        case 'screenshot':
            return tt('Screenshot');
        case 'share':
            return tt('Share');
        default:
            return tt('Manual');
    }
}

function getTypeName(type: number): string {
    switch (type) {
        case TransactionType.Income:
            return tt('Income');
        case TransactionType.Expense:
            return tt('Expense');
        case TransactionType.Transfer:
            return tt('Transfer');
        case TransactionType.ModifyBalance:
            return tt('Balance Adjustment');
        default:
            return tt('Unknown');
    }
}

function getAmountColorClass(item: RecognizedReceiptImageResponse): string {
    if (item.type === TransactionType.Income) {
        return 'text-success';
    } else if (item.type === TransactionType.Expense) {
        return 'text-error';
    }

    return '';
}

function formatAmount(item: RecognizedReceiptImageResponse): string {
    const cents = item.sourceAmount ?? item.destinationAmount ?? 0;
    const value = (cents / 100).toFixed(2);

    if (item.type === TransactionType.Income) {
        return '+' + value;
    } else if (item.type === TransactionType.Expense) {
        return '-' + value;
    }

    return value;
}

function formatTime(unixTime?: number): string {
    if (!unixTime) {
        return '';
    }

    const date = new Date(unixTime * 1000);

    if (isNaN(date.getTime())) {
        return '';
    }

    const pad = (value: number) => (value < 10 ? '0' + value : '' + value);

    return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function getCategoryName(id?: string): string {
    if (!id) {
        return '';
    }

    return transactionCategoriesStore.allTransactionCategoriesMap[id]?.name ?? '';
}

function getAccountName(id?: string): string {
    if (!id) {
        return '';
    }

    return accountsStore.allAccountsMap[id]?.name ?? '';
}

function getTagNames(tagIds?: string[]): string {
    if (!tagIds || tagIds.length < 1) {
        return '';
    }

    const names: string[] = [];

    for (const tagId of tagIds) {
        const name = transactionTagsStore.allTransactionTagsMap[tagId]?.name;

        if (name) {
            names.push(name);
        }
    }

    return names.join(', ');
}

defineExpose({
    open
});
</script>

<style scoped>
.task-list {
    border-right: 1px solid rgba(var(--v-border-color), var(--v-border-opacity));
}

.image-preview {
    cursor: pointer;
}

.preview-full {
    max-height: 90vh;
    background-color: #000;
    cursor: pointer;
}
</style>
