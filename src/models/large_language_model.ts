export interface RecognizedReceiptImageResponse {
    readonly type: number;
    readonly time?: number;
    readonly categoryId?: string;
    readonly sourceAccountId?: string;
    readonly destinationAccountId?: string;
    readonly sourceAmount?: number;
    readonly destinationAmount?: number;
    readonly tagIds?: string[];
    readonly comment?: string;
}

export type RecognizedReceiptImageResponses = RecognizedReceiptImageResponse[];

export interface RecognitionTask {
    readonly taskId: string;
    readonly status: number;
    readonly progress: number;
    readonly progressText?: string;
    readonly source?: string;
    readonly createdAt: number;
    readonly startedAt?: number;
    readonly completedAt?: number;
    readonly transactionCount?: number;
    readonly transactions?: RecognizedReceiptImageResponse[];
    readonly imported?: boolean;
    readonly importedCount?: number;
    readonly reviewNote?: string;
    readonly reviewed?: boolean;
    readonly importUndone?: boolean;
    readonly errorMessage?: string;
}
